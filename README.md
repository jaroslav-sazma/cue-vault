# Cue: Vault & View (for Google Drive)

Cue: Vault & View (for Google Drive), Cue Vault for short, is a Mac app for the few small files you
would least like to lose or to see leaked: photos of your ID card and passport, certificates and
their keys, recovery codes, a signed contract. That is what it is made for — a handful of sensitive
documents, kept safe and still at hand.

At heart it is very simple. The vault is one encrypted file, `vault.cuevault`, in your Google Drive,
which keeps it and brings it to your other devices like any other file. Unlocking it with Touch ID
or your Mac's password unpacks it onto a temporary, encrypted disk on the Mac named **Vault** —
**Trezor** when Cue Vault speaks Czech — and you work with the files there as on a USB stick: open,
edit, add and delete them. Locking packs your changes back into the one file, and the disk
disappears. On an Android phone, the launcher
[Cue: React & Act](https://github.com/jaroslav-sazma/cue-launcher) opens the same file, read-only.
The vault has a master password of its own, apart from your Google account, so someone who gets into
your Google account finds only a file they cannot read.

Say a website asks you for a scan of your passport: unlock the vault, drag the scan from the
**Vault** disk into the browser, and lock the vault again — or just lock the Mac's screen, which
locks the vault too. If you know OneDrive's Personal Vault, the idea is similar: one protected place
for your most sensitive files, behind a lock of its own — here in Google Drive.

- **Private by design.** No account, no server, no telemetry. The app never connects to the
  internet: it reads and writes the vault file on your Mac's disk, and Google Drive's own app syncs
  it.
- **Nothing unencrypted on a disk.** The temporary disk is an encrypted disk image whose key exists
  only in Cue Vault's memory, and it is deleted once the vault locks.
- **Yours without the apps.** The file format is open and documented, and a short script opens the
  vault on any computer, should every device with the apps be gone.
- **Free and open source.** GPL-3.0-or-later, no ads, nothing to buy.

## Contents

- [What it protects against](#what-it-protects-against)
- [Getting started](#getting-started)
- [The window, the menus and the Dock](#the-window-the-menus-and-the-dock)
- [Setting up](#setting-up)
- [Unlocking](#unlocking)
- [Working and locking](#working-and-locking)
- [When a lock cannot finish](#when-a-lock-cannot-finish)
- [When the file changes, moves or goes missing](#when-the-file-changes-moves-or-goes-missing)
- [If Cue Vault or the Mac stops](#if-cue-vault-or-the-mac-stops)
- [Size and disk space](#size-and-disk-space)
- [Earlier versions](#earlier-versions)
- [Changing the password](#changing-the-password)
- [The recovery sheet](#the-recovery-sheet)
- [Forgetting the vault](#forgetting-the-vault)
- [On the phone](#on-the-phone)
- [Recovering the vault without the apps](#recovering-the-vault-without-the-apps)
- [Privacy and security](#privacy-and-security)
- [Download, updates and verifying](#download-updates-and-verifying)
- [Reporting a bug](#reporting-a-bug)
- [Contributing](#contributing)
- [License](#license)

---

## What it protects against

- **Someone in your Google account** sees one file they cannot read: everything in it, file names
  included, is encrypted with a key that only your master password opens.
- **Someone at your Mac** cannot unlock a locked vault without Touch ID or your Mac's password.
- **The other accounts on your Mac** cannot open the unlocked vault: its disk sits in a folder only
  your account can open.
- **A copy of your Mac's disk** — a stolen Mac, a Time Machine backup, a disk read after a crash —
  holds nothing of the vault but its encrypted file and, at most, an encrypted disk image whose key
  never left the memory of the Cue Vault that made it.
- **An old password that leaked** opens nothing new: changing the password changes the key, so it
  opens only the copies from before the change.

What it does not protect against: anyone who knows your Mac's password can unlock the vault on that
Mac. While the vault is unlocked, a malicious app on the Mac, or an administrator acting as root,
can read it, and a backup tool that follows links can copy its files through the link in your home
folder. And an app you open a file from the vault in may keep its own copy — a preview in its cache,
a recent-documents entry, an attachment in a draft; Cue Vault keeps Spotlight off the **Vault** disk
and clears the Quick Look previews macOS kept after each lock, but what other apps keep is beyond
its reach.

---

## Getting started

### What you need

- A Mac with Apple silicon on macOS 27 or later.
- Free space on the Mac's startup disk for the unlocked vault, on top of 20 GiB that Cue Vault
  always leaves free for macOS (see [Size and disk space](#size-and-disk-space)).
- [Google Drive for desktop](https://www.google.com/drive/download/), signed in, to keep the vault
  in the cloud. Cue Vault reads and writes the file only on the Mac's disk, and Google Drive's own
  app does the syncing.
- Touch ID is optional: without it, your Mac's password unlocks the vault.

The vault is just a file, so any folder you can write to works too — one another app syncs, say, or
a USB stick — but Cue Vault is built and tested for Google Drive, and this guide assumes it. Cue
Vault keeps no copies of its own, so a vault kept only on the Mac is lost with the Mac.

### Installing

Download `Cue-Vault-<version>.dmg` from
[Releases](https://github.com/jaroslav-sazma/cue-vault/releases), open it and drag **Cue Vault** to
Applications. Start it from there; macOS asks once whether to open an app downloaded from the
internet. [Verifying a download](#verifying-a-download) shows how to check that you have the genuine
build.

### Permissions

macOS asks once for each of these, when Cue Vault first needs it:

- **Notifications**, the first time the vault has something to tell you — a lock that could not
  save, say. Without them, the window still shows the last notice; only the notice that a disk tool
  stopped answering has nowhere else to go (see
  [When a lock cannot finish](#when-a-lock-cannot-finish)).
- **Files in Google Drive**, or in Documents or Desktop, when the vault file is kept there.

If you said no, change it in System Settings: under Notifications for the first, under Privacy &
Security for the other.

---

## The window, the menus and the Dock

Cue Vault is an ordinary app in the Dock, with no icon in the menu bar and nothing that starts at
login. Start it from Applications, or by double-clicking a vault file in Finder. It comes in English
and Czech: it shows Czech when Czech comes before English among your Mac's preferred languages
(System Settings › General › Language & Region), and English otherwise; this guide quotes the
English labels.

**The window** shows what you need most. Before a vault is set up, it explains what a vault is and
offers **New Vault…** and **Open Existing Vault…**. Once one is set up, it shows the vault file's
name and its state — **Locked**, **Unlocking…**, **Unlocked**, **Locking…**, **Updating…** or
**Vault file not found**, and after trouble **Unlocked from the last session** or **Unlocked, its
disk not available** — with **Unlock** or **Lock** beside it, and **Show in Finder** while it is
unlocked, dimmed while Finder cannot show its disk. Below them are the folder the file is in, with
**Locate Vault…** when the file is not found — and, while the vault is locked, **Remove from Cue
Vault…**, which forgets it as **Forget This Vault…** does — and **Last Written**, when the vault was
last written. The last notice the vault gave stays in the window, with the file it is about where a
notification may not name it, until you click **Dismiss** or Cue Vault quits.

**Settings…** in the **Cue Vault** menu (⌘,) holds what you need less often: **Open in Finder After
Unlocking**, **Lock Even When Files Are Open**, **Change Location…**, **Change Password…**,
**Recovery Sheet…** and **Forget This Vault…**.

**The File menu** has **New Vault…** (⌘N) before a vault is set up, **Open Vault…** (⌘O), and
**Unlock Vault** or **Lock Vault** with **Show in Finder**. **Open Vault…** works like **Open
Existing Vault…** until a vault is set up; after that, the file you pick is opened as if you had
double-clicked it in Finder. **About Cue Vault** in the **Cue Vault** menu shows the version.

**The Dock menu** — Control-click the icon — shows the vault's state and offers **Unlock Vault**, or
**Lock Vault** and, while Finder can show its disk, **Show in Finder**.

**How long it runs.** Cue Vault runs only for as long as it has a reason to:

- While the vault is locked or not set up, closing the window quits Cue Vault.
- While the vault is unlocked, or being unlocked or locked, closing the window leaves Cue Vault
  running in the Dock, so it can lock the vault when you lock the screen or the Mac goes to sleep;
  its Dock icon, or one of its notifications, brings the window back. Once the vault locks with no
  window open, Cue Vault quits by itself, also while it is hidden.
- Whenever the vault needs you with no window open — the master password, a question, a notice the
  window has not shown yet — Cue Vault comes to the front and shows it, so you see it even with
  notifications off.

---

## Setting up

1. In the Cue Vault window, click **New Vault…**.
2. **Folder** offers the folder Google Drive for desktop syncs, **My Drive** — whatever its name in
   your language — when Google Drive for desktop is installed, and your home folder otherwise;
   **Choose…** picks another. A folder that takes no new files, such as the top folder of your
   account in Google Drive or **Shared drives**, is refused as soon as you pick it: *Cue Vault
   cannot save into this folder. In Google Drive, choose My Drive or one of your own folders in it.*
   **File Name** is `vault.cuevault` unless you change it.
3. Type the master password twice. It needs at least 8 characters, but make it a long passphrase —
   four or five unrelated words, say: if your Google account is ever taken over, the file can be
   copied and attacked offline, where only the password's length protects it.
4. Click **Create Vault**. The empty vault is written, and the **Vault Recovery Sheet** opens; print
   it (see [The recovery sheet](#the-recovery-sheet)).

Keep the master password in a password manager and on paper in a safe place. It is the one thing
that cannot be replaced: without it nobody can open the vault, not even the apps.

In Google Drive, make the vault file available offline (Control-click it in Finder and choose the
offline option Google Drive offers), so the Mac keeps a copy of its own and unlocking does not wait
for a download.

To use a vault made on another Mac, click **Open Existing Vault…** instead and pick its file, or
double-click the file in Finder; the master password is asked once.

---

## Unlocking

Click **Unlock** in the window, choose **Unlock Vault** in the File menu or the Dock menu, or
double-click the vault file in Finder. The Mac asks for Touch ID or your Mac's password, and the
vault opens as a disk named **Vault** — **Trezor** when Cue Vault speaks Czech — with a link of that
name in your home folder. A Finder window shows your home folder with the link selected:
double-click it, or click the disk under Locations in Finder's sidebar, to see the vault's files.
**Open in Finder After Unlocking** in **Settings…**, on until you turn it off, decides whether that
window opens by itself; **Show in Finder**, or a double-click on the vault file while the vault is
unlocked, opens it any time the disk is there. The link puts the files one click away in every
Finder window and every Open or Save dialog, and disappears when the vault locks, or at the next
start after a crash. If something of yours in the home folder already bears that name, it is left as
it is, and the link gets a number, as Finder numbers a copy: **Vault 2**, then **Vault 3**.

The first unlock on a Mac asks for the master password instead, in the **Vault Password** window,
and so does the first unlock after the password was changed on another device: the Mac then keeps
the vault's key in its keychain, where only Touch ID or your Mac's password lets it out.

Each unlock makes a new encrypted disk image for the vault, with a key that exists only in Cue
Vault's memory, in `~/Library/Application Support/Cue Vault/Session/`, a folder only your account
can open and that Time Machine leaves out. The **Vault** disk is mounted on the `Mount` folder
inside it rather than under `/Volumes`, so the other accounts on this Mac cannot reach it, yet
Finder lists it under Locations, with an eject button, as any disk — except while it is read-only,
as while a lock reads it, and while it is one an earlier run of Cue Vault left (see
[If Cue Vault or the Mac stops](#if-cue-vault-or-the-mac-stops)). While no disk is mounted there,
that `Mount` folder is closed even to you, as a file put into it would lie unencrypted on the Mac's
own disk; should something be in it all the same, the unlock stops before it mounts anything, and
**The Mount folder is not empty** offers **Show Folder**: move what is in it elsewhere, then unlock
again.

The unlock reads the vault file once, checking each piece of it before its files go onto the disk.
If the file turns out damaged part way, the unlock stops and deletes the image with whatever it
held; the vault stays locked and the file as it was. It stops the same way, with **Vault not
unlocked**, should macOS report Spotlight indexing on for the new, still empty disk, and with a
message that the disk could not be set up when Cue Vault cannot find that out or cannot mark the
disk as one Spotlight leaves alone. Without enough free space on the Mac for the vault's content
(see [Size and disk space](#size-and-disk-space)), it stops before it makes anything and says so.

---

## Working and locking

While the vault is unlocked, nothing is written to the vault file: what you change stays on the
**Vault** disk until the vault locks. The vault locks — its changes written into the file, the disk
ejected and its image deleted — when you:

- click **Lock** in the window, or choose **Lock Vault** in the File menu or the Dock menu;
- lock the Mac's screen, switch to another user, or the Mac goes to sleep;
- eject the **Vault** disk in Finder, or unmount or eject it in Disk Utility;
- quit Cue Vault — ⌘Q, or **Quit** in the Dock menu — or log out, restart or shut down the Mac: Cue
  Vault never quits with the vault unlocked.

A lock first makes the disk read-only, so nothing can change while it reads it. Then it compares the
files with what the unlock put there — every file's name, size and modification time — and writes
the vault file only if something changed: a vault you only looked at is not written at all, and
Google Drive has nothing to sync. A lock takes about a second. An app that has macOS ask it before a
disk is mounted or ejected can hold it up for about ten seconds more while it is slow to answer; the
vault stays as it is meanwhile.

Save and close the documents you opened from the vault before you lock it or leave the Mac, whose
screen lock or sleep locks it for you. Most document apps — TextEdit and Preview among them — read a
file and close it again, so a lock goes ahead while they show it, and edits you have not saved in
them never reach the vault.

**What the vault keeps.** Files and folders, with their names, contents and modification times;
permissions, Finder tags and other extended attributes are not kept. A lock leaves out `.DS_Store`
files and files whose names start with `._`, wherever they are, and the disk's own system folders at
its top, such as `.fseventsd`, `.Spotlight-V100`, `.TemporaryItems` and `.DocumentRevisions-V100`.
An item whose name starts with `._` but is not the file macOS keeps such names for — a note you
named `._ideas.txt`, say — is not left out silently: the lock does not save, and **Vault not saved**
asks you to rename or remove it, while the window names it.

**Deleted files.** What you move to the Trash from the **Vault** disk — with ⌘⌫, say — stays in that
disk's own Trash until you lock the vault, and Finder's Trash shows it meanwhile, so you can still
put it back from there. It has left the vault, though: the next lock saves the vault without it.
Locking empties the **Vault** disk's Trash: it goes with the disk, and nothing of it is left on your
Mac. A file deleted by mistake and locked away is still in the older versions of the vault in Google
Drive's version history (see [Earlier versions](#earlier-versions)).

**Ejecting the disk.** Ejecting the **Vault** disk in Finder — with the eject button beside it in
the sidebar, say — or in Disk Utility or another app, even by force while files on it are open,
locks the vault as any lock does, also after you renamed the disk in Finder: Cue Vault takes the
disk back, read-only and hidden at its private place, saves it and removes it. An eject that comes
while a lock is under way already — while the screen lock's lock is saving, say — makes that lock
start over instead of failing. A disk another app mounted somewhere else locks the vault once it is
unmounted or ejected there, and a disk the vault had already saved is simply removed, as nothing is
lost.

---

## When a lock cannot finish

As a rule, a lock that cannot finish keeps your changes — on the vault's disk, which stays unlocked,
or in a copy of the vault file — and a notice says what happened. A notification never names a file
from inside the vault, as it may show on the lock screen; the Cue Vault window names it.

**Files that are open.** While an app holds a file from the vault open, the disk cannot be
unmounted, and nothing is written. A lock you asked for then shows **Files from the vault are
open**, naming the app when Cue Vault can tell which — "Preview has a file from the vault open.",
say. **Cancel** leaves the vault unlocked, so you can save and close the file and lock again; **Lock
Anyway** closes the vault's files for that app and locks, and changes not saved in that app are
lost. A lock Cue Vault makes by itself — at the screen lock, sleep or a switch to another user —
leaves the vault unlocked instead, and **Vault still unlocked** names the app; lock the vault once
you have closed the file. With **Lock Even When Files Are Open** turned on in **Settings…** — it is
off until you turn it on — these locks lock anyway, as **Lock Anyway** does.

**A lock that cannot save.** If the vault holds a link, an alias, a file of 8 GiB or more (see
[Size and disk space](#size-and-disk-space)) or another item or name it cannot keep, if the vault
file cannot be read — as when Google Drive has not downloaded it — or if the Mac lacks the space to
write the new file, **Vault not saved** says why, and the vault stays unlocked and writable until
you fix it and lock again.

**A disk that cannot be attached again.** If Cue Vault cannot take back a disk that was ejected, the
vault stays unlocked, with your changes in the image and the image's key in Cue Vault's memory:
**Vault still unlocked** says that its disk is not available right now, the window shows **Unlocked,
its disk not available** with what macOS answered, and the next lock or unlock tries again. A lock
you ask for then shows **The vault's disk is not available** with **Keep Unlocked** and **Close
Without Saving…**, which the window offers too (and **Show Folder** while the `Mount` folder holds a
file). Choose **Close Without Saving…** only when the disk will not come back: once you confirm, Cue
Vault tries to attach it once more and, if that still fails, deletes the image and forgets its key,
so the changes since the unlock are lost and the vault file keeps the version from before. Only a
gone image, or a session an earlier run of Cue Vault left without its key, loses the changes without
asking, and **Vault closed without saving** says so.

**Only the vault's own disk.** Before each step that mounts, unmounts or ejects the disk, Cue Vault
checks again with macOS that it is still the image it made for the vault. If it cannot confirm that,
it leaves the disk alone and the vault unlocked; lock it again to retry. **Vault not saved** then
means that nothing was written, and **Vault saved, disk left** — shown too when macOS could not
remove the disk — that your changes are written and only the disk stayed, read-only now: the next
lock only removes it, quitting, logging out, restarting and shutting down go ahead, as nothing is
lost, and should Cue Vault quit first, its next start removes the disk without asking.

**A disk tool that does not answer.** Every step on the vault's disk waits for one of macOS's tools,
such as `diskutil`, and every later step, a quit's lock included, waits behind it. Should one stop
answering, **Vault is waiting for macOS** says so after 30 seconds, naming the tool and the step,
and goes away once the tool finishes. Its **Stop Waiting** ends the tool, and the vault stays as it
was: a lock leaves it unlocked with its content on its disk, an unlock does not unlock, and a quit
or a logout that waited does not happen; should the tool not end, the notification comes back, and
**Stop Waiting** then ends it at once. Without notifications allowed for Cue Vault, nothing tells
you, and the vault waits until the tool answers. Cue Vault's own unmount of the disk is no tool:
should it hang, nothing says so, and there is no **Stop Waiting** for it.

**Quitting and logging out.** Quitting while an app holds a file from the vault open offers **Don't
Quit** or **Lock Anyway and Quit**. Content that cannot be saved at all — an item the vault cannot
keep, say — keeps Cue Vault from quitting, and an alert says why; a disk that cannot be attached
again brings **The vault cannot be saved** with **Don't Quit** or **Quit Without Saving**, which
closes the vault without its changes. A logout, restart or shutdown locks anyway without asking, and
should even that fail to save the vault, Cue Vault stops the logout and a notice says why — unless
the disk cannot be attached again, as then nothing could ever save it: the logout goes ahead, the
changes since the unlock are lost, and the next start deletes the image and says so with **Last
session's changes lost**.

---

## When the file changes, moves or goes missing

**Changed elsewhere.** Write to the vault from one Mac at a time. If the file changed after this Mac
unlocked it — another Mac locked its own copy meanwhile — the lock does not overwrite it, not even
when Google Drive brings that version in while the lock is saving: your changes go into a copy
beside it, such as `vault.conflict.cuevault`, and **Vault changed elsewhere** names it. Open both
and carry over what you need; to make the copy your vault, double-click it and choose **Use This
File Instead**.

**Moved or gone.** Cue Vault follows the file when you move or rename it, and looks for it whenever
it starts and whenever you switch to it — only where the file was, without downloading anything. If
the file is gone — deleted in Google Drive, say, or moved to the trash — the window shows **Vault
file not found** with **Locate Vault…** and **Remove from Cue Vault…**, and **The vault file is
gone** asks once what to do, pointing to the trash and, for a file kept in Google Drive, to its
version history: **Locate Vault…** lets you pick it, **Remove from Cue Vault…** makes Cue Vault
forget the vault after one more question, as **Forget This Vault…** does, and **Not Now** leaves it
as it is. It asks again only once the file was found in between, never on top of another alert, and
not while the vault is unlocked, whose lock puts your changes into an emergency copy (see below); it
asks after the lock instead. Unlocking a vault whose file is not found offers **Locate Vault…** as
well. A vault file moved into Cue Vault's session folder counts as not found too, and the message
says where it went: move it out of there, then locate it.

**Out of reach.** If the folder that held the file is missing, empty or unreadable itself — Google
Drive's folder while Google Drive for desktop is signed out, or a disk that is not connected — the
file is only out of reach, and Cue Vault says so instead: **Google Drive's folder is not available**
asks whether Google Drive is running, or **The vault file's place is not available** names the
folder, and both offer only **Locate Vault…** and **Not Now**. A vault you no longer want, say once
you have left Google Drive, goes with **Remove from Cue Vault…** in the window.

**Another copy.** **Change Location…** in **Settings…**, offered while the vault is locked, switches
to another copy of the same vault — after a move to another Google account, say — once Touch ID or
the master password confirms it. Double-clicking a copy of your vault — a conflict copy or an
emergency copy, say — asks what to do with it: **Use This File Instead** makes it your vault's file
and unlocks it, **Unlock Your Vault** unlocks the file you use now. Double-clicking another vault
asks **Use “…” as your vault instead?**; your current vault is locked first, and its file stays
where it is.

**Emergency copies.** Changes locked while the file cannot be found are not lost: they go into
`~/Library/Application Support/Cue Vault/Unsaved/` as a file such as
`vault 20261113T101500Z.cuevault`, and **Vault file not found** tells you its name. The same happens
when the file is there but neither it nor a conflict copy beside it can be written: **Vault file not
written** names the copy. Such a copy is a complete vault file, encrypted like the vault itself; to
carry on with it, double-click it and choose **Use This File Instead**, or move it where your vault
belongs first. Cue Vault never deletes it, so delete it yourself once you no longer need it. A file
that is there but cannot be read, as one Google Drive has not downloaded, is no missing file: the
lock does not save (see [When a lock cannot finish](#when-a-lock-cannot-finish)).

---

## If Cue Vault or the Mac stops

**Cue Vault crashes or is killed while the vault is unlocked.** The **Vault** disk stays where it
is, still unlocked, with your changes on it. Start Cue Vault again: it shows the vault as **Unlocked
from the last session** and asks **Cue Vault was not closed properly**, and the window offers the
same choices until you make one:

- **Save and Lock** is an ordinary lock. It asks for Touch ID or the master password first, as the
  last session's key is gone with it, and writes the vault file even if nothing changed.
- **Discard Changes…** asks once more, then ejects the disk and deletes its image without saving:
  the vault file keeps the version from before that unlock.
- **Not Now** leaves the vault unlocked and writable, even if Cue Vault stopped in the middle of a
  lock.

Until you choose, the disk is hidden from Finder, with no link in your home folder and no **Show in
Finder**, so that it is not ejected there by mistake: without the last session's key, Cue Vault
could not attach it again, and the changes on it would be lost. To work in it, choose **Save and
Lock** and unlock the vault again. Should Cue Vault's note of the session be missing or damaged, it
cannot tell which version of the vault file the session was unlocked from, so **Save and Lock**
writes the changes into a conflict copy beside the file, never over it. Until you start Cue Vault
again, the disk stays readable at its private place for your account.

A disk the last session had already saved, which only could not be removed, is removed at the start
without asking while it is still read-only; should that fail, **The vault's disk was left attached**
offers **Lock**, which removes it. If something made it writable meanwhile — Disk Utility, say — it
may hold changes made since, so Cue Vault offers it like any other disk the last session left.

**The Mac restarts, shuts down or loses power without Cue Vault locking the vault** — after a crash
of Cue Vault, say, or a power cut. The image's key existed only in the memory of the Cue Vault that
made it, so the image can never be opened again: the next start deletes it, and **Last session's
changes lost** says that the changes since that unlock were not saved and that the vault file holds
the version from before. Nothing else is lost, and nothing readable is left on the Mac.

A disk image Cue Vault finds at a start that it cannot confirm as its own — attached by another
account, say — is left alone, and **Vault's disk left alone** says so; the vault does not unlock
until a restart of the Mac has removed it.

---

## Size and disk space

Cue Vault is made for small files, but it sets the vault no size limit of its own: a vault can hold
as much as the Mac has room for. What it needs is free space on the Mac's startup disk, where the
session's image lives:

- **To unlock**, room for the vault's content — about the size of the vault file — on top of 20 GiB
  that Cue Vault always leaves free for macOS. Without it, the unlock says there is not enough free
  space.
- **While unlocked**, the image grows as you add files, taking the Mac's disk space as it does, and
  deleting a file does not always give that space back before the lock. The **Vault** disk has room
  for twice the vault's size or 8 GiB more, whichever is larger, while leaving at least 20 GiB free
  on the Mac's disk at the unlock. Should it fill up — files in its Trash take room until the Trash
  is emptied or the vault locks — lock the vault and unlock it again: the new disk is sized for the
  vault as it is then.
- **To lock** a changed vault, room for one more copy of the vault file for a moment, as the new
  file is written in full before it replaces the old one. Without it, **Vault not saved** says so
  and the vault stays unlocked.

Once the vault locks, its image is deleted and all of that space comes back. Cue Vault never loads
the vault whole into memory, so a large vault only takes longer.

One limit comes from the vault file's format: no single file in the vault can be 8 GiB or larger, as
8 GiB less one byte is the most it holds. A lock that meets such a file shows **Vault not saved**,
the Cue Vault window names the file, and the vault stays unlocked and writable until you move that
file off the **Vault** disk, or split it, and lock again.

---

## Earlier versions

Cue Vault keeps no copies of the vault file of its own: the only history of the vault is the one
where you keep it. Google Drive keeps the earlier versions of every file for 30 days or up to 100
versions, unless you mark one to keep forever, and keeps a deleted file in its trash for 30 days.
Every lock that changed something writes one new version, so each version is the vault as one lock
left it. Another sync service may keep versions of its own; the steps below are Google Drive's.

To go back to an earlier version:

1. Lock the vault on this Mac, and on any other Mac that has it unlocked.
2. On [drive.google.com](https://drive.google.com), right-click `vault.cuevault`, choose **File
   information** › **Manage versions**, and download the version you want with the ⋮ menu beside it.
3. To make it the vault again, choose **Upload new version** in the same window and pick the file
   you downloaded; Google Drive for desktop then brings it to the Mac, and the next unlock opens it.
   To take only some files out of it instead, open the download with the script under
   [Recovering the vault without the apps](#recovering-the-vault-without-the-apps), and delete what
   it wrote once you are done.

An earlier version opens with the master password that was in force when it was written.

---

## Changing the password

**Change Password…** in **Settings…** asks for the current password and the new one twice. The vault
gets a new key and its content is encrypted anew. Your other devices ask for the new password at
their next unlock. Older versions of the file in Google Drive's version history, and conflict or
emergency copies written before the change, keep opening with the old password only. Update where
you keep the password written down. While the vault is unlocked, the password changes only if
nothing on the **Vault** disk changed since the unlock; otherwise lock it first. If the vault file
changes meanwhile — Google Drive brings in a version another Mac wrote — the password is not
changed, and a message says so.

---

## The recovery sheet

**Recovery Sheet…** in **Settings…** shows, ready to print with **Print…**: the vault file's name
and folder, its vault ID, the steps of
[Recovering the vault without the apps](#recovering-the-vault-without-the-apps) in short, and a line
for where your master password is kept. It never shows the password itself, and nothing should be
written there that gives it away.

---

## Forgetting the vault

**Forget This Vault…** in **Settings…**, offered while the vault is locked, makes Cue Vault stop
using it and removes from this Mac its key and where its file is; **Open in Finder After Unlocking**
and **Lock Even When Files Are Open** stay as you set them. The file itself stays where it is:
**Open Existing Vault…** or a double-click brings it back. When the vault file is gone, **Remove
from Cue Vault…** in **The vault file is gone** does the same (see
[When the file changes, moves or goes missing](#when-the-file-changes-moves-or-goes-missing)).

---

## On the phone

On an Android phone, the launcher Cue: React & Act opens the same vault file read-only, through the
Google Drive app: once unlocked with the master password, and from then on with your fingerprint,
face or screen lock, the vault's files appear in the phone's file manager and in every app's file
picker. Everything that changes the vault — its files and its password — happens here on the Mac.
The [launcher's README](https://github.com/jaroslav-sazma/cue-launcher#vault) describes the phone's
side.

---

## Recovering the vault without the apps

The vault opens on any Mac, Windows or Linux computer with nothing but the file, the master password
and a short Python script, should every device with the apps be gone. The script,
[`cuevault.py`](https://github.com/jaroslav-sazma/cue-launcher/blob/main/scripts/cuevault.py), lives
in the repository of Cue: React & Act beside the vault format's
[specification](https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/vault-format.md).

1. Get the vault file: on [drive.google.com](https://drive.google.com), find `vault.cuevault` and
   download it — from the trash, or an earlier version through **Manage versions**, if need be. A
   copy on a USB stick or an emergency copy from the Mac works the same.
2. Install Python 3.9 or newer: on a Mac, `python3` in Terminal offers to install it; on Windows,
   use the installer from [python.org](https://www.python.org/downloads/); on Linux, your
   distribution's package.
3. From the launcher's
   [scripts folder](https://github.com/jaroslav-sazma/cue-launcher/tree/main/scripts), download
   `cuevault.py` and `cuevault-requirements.txt` into one folder, and put the vault file beside
   them.
4. In Terminal (on Windows, Command Prompt), in that folder, install the one dependency the script
   needs, pinned with its hashes, and open the vault:

```
python3 -m venv cuevault-venv
cuevault-venv/bin/pip install --require-hashes -r cuevault-requirements.txt
cuevault-venv/bin/python cuevault.py extract vault.cuevault -o vault.tar
mkdir vault
tar xf vault.tar -C vault
```

On Windows:

```
py -m venv cuevault-venv
cuevault-venv\Scripts\pip install --require-hashes -r cuevault-requirements.txt
cuevault-venv\Scripts\python cuevault.py extract vault.cuevault -o vault.tar
mkdir vault
tar xf vault.tar -C vault
```

`extract` asks for the master password and checks the whole file as it decrypts it. It writes into a
temporary file in the output folder, which it removes if anything fails, and `vault.tar` appears
only once everything checked out; the files then are in the `vault` folder. If it says the password
is wrong, so it is — or the file is a copy from before a password change. If it says the file is
corrupt, try an earlier version from Google Drive's version history. If it reports `bad_archive`,
every byte of the file checked out but its content breaks the format's rules;
`--keep-invalid-archive` writes it all the same, and then list it with `tar tvf vault.tar` before
unpacking it into an empty folder. On an Intel Mac, installing the dependency needs a Rust
toolchain.

`vault.tar` and the `vault` folder are not encrypted: delete them once you are done.

---

## Privacy and security

Cue Vault never connects to the internet, not even to check for updates; the vault file reaches
Google Drive only through Google Drive's own app. [PRIVACY.md](PRIVACY.md) lists what the app keeps
on your Mac. [docs/security.md](docs/security.md) describes what it stores, how it is signed, how it
keeps to the vault's own disk and the risks that remain. To report a vulnerability, follow
[SECURITY.md](SECURITY.md) rather than opening a public issue.

---

## Download, updates and verifying

Each release on the [Releases](https://github.com/jaroslav-sazma/cue-vault/releases) page carries a
disk image, `Cue-Vault-<version>.dmg`, and its checksum, `Cue-Vault-<version>.dmg.sha256`. The app
inside is signed with the developer's Developer ID (team `ZMAK33FWYB`), notarized by Apple and
stapled, and so is the disk image; it is distributed outside the Mac App Store.

### Updates

The app does not update itself, and it does not check for updates: that would mean contacting a
server. To update, lock the vault and quit Cue Vault, download the new disk image and drag **Cue
Vault** to Applications again, replacing the old one. The vault, its key in the keychain, the
settings and the macOS permissions carry over.

### Verifying a download

In Terminal, in the folder with both downloaded files, check the disk image against its checksum:

```
shasum -a 256 -c Cue-Vault-1.0.0.dmg.sha256
```

It answers `OK` after the file name when the image is intact. Then, with the app in Applications,
check its signature:

```
spctl -a -vv "/Applications/Cue Vault.app"
codesign -dv "/Applications/Cue Vault.app"
```

`spctl` should say the app is `accepted`, with `Notarized Developer ID` as its source and an origin
that ends in `(ZMAK33FWYB)`. `codesign` should show `Identifier=app.cue.vault` and
`TeamIdentifier=ZMAK33FWYB`. Anything else is not a build from this repository's releases.

---

## Reporting a bug

Report bugs as [issues in this repository](https://github.com/jaroslav-sazma/cue-vault/issues), with
the app's version, which **About Cue Vault** in the **Cue Vault** menu shows, and the macOS version.
Never attach the vault file, your master password or names of files inside the vault. A bug in the
phone's side belongs in the
[launcher's issues](https://github.com/jaroslav-sazma/cue-launcher/issues).

---

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers building the
app, the rules the code follows and the checks it has to pass.

Cue: Vault & View (for Google Drive) is designed, directed and tested by its maintainer, with AI
coding assistants contributing to the code.

---

## License

Cue: Vault & View (for Google Drive) is free software under the
[GNU General Public License, version 3 or later](LICENSE). [NOTICE](NOTICE) adds two terms under the
license's section 7: a changed copy you hand out has to be marked as different, for example with a
name and a bundle identifier of its own, and the license grants no trademark rights to the names
"Cue:", "Cue: Vault & View" and "Cue Vault" or to the Cue: icon. The vault format's specification,
its reference script and its test vectors are dedicated to the public domain under CC0 1.0, so
anyone may read and write vaults on any platform under any license.

This is an independent project, not affiliated with, endorsed by, or sponsored by Google or
Microsoft. Google Drive is a trademark of Google LLC. Microsoft and OneDrive are trademarks of the
Microsoft group of companies; OneDrive is named here only for comparison.
