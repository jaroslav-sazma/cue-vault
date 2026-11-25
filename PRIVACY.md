# Privacy Policy — Cue: Vault & View (for Google Drive)

*Last updated: 2026-11-17. Applies to the macOS app `app.cue.vault`, developed by Jaroslav Sazma
([contact](#contact)).*

**Cue Vault sends nothing to its developer or to any third party, and it never connects to the
internet.** The app has no telemetry, no analytics, no ads, no crash reporting and no accounts, and
it checks for no updates. It makes no network connection of its own at all. Everything it handles
stays on your Mac, except the vault file if you keep it in a folder that Google Drive for desktop
syncs: then Google Drive's own app uploads it, as a file nobody can read without your master
password (see [The vault file](#the-vault-file)).

## The vault file

The app reads and writes the vault file only on your Mac's disk, in the folder you chose. When that
folder is in your Google Drive, Google Drive's own app uploads the file and keeps its versions,
under Google's terms; Cue Vault never talks to Google itself. The file is encrypted on the Mac
before it is written — the names of the files inside it included — and nobody can read it without
your master password, which the app never stores and never sends anywhere.

Conflict copies of the vault file (`vault.conflict.cuevault`, say), which a lock writes when the
file changed after you unlocked it, go beside the vault file, so Google Drive syncs them too. They
are encrypted the same way.

## Stored on your Mac

- **In the data protection keychain:** in the distributed build, the vault's key, which macOS hands
  out only after Touch ID or your Mac's password. It never leaves this Mac and is not synced through
  iCloud Keychain.
- **In `~/Library/Application Support/Cue Vault/Session/`:** while the vault is unlocked, its files,
  in an encrypted disk image made for that unlock, whose key exists only in the app's memory,
  mounted in that folder, which is yours and which the other accounts on the Mac cannot open; the
  image is deleted when the vault locks or is closed without saving. Beside it, a record of the
  session — the vault's identifier, the disk's identifier, the length and header of the vault file
  it was unlocked from, whether the unlock finished putting the vault's files on the disk, whether a
  lock saved them and the name of the link in your home folder — never anything from inside the
  vault.
- **In your home folder:** while the vault's disk is there, a link named `Vault` — `Trezor` when Cue
  Vault speaks Czech, or `Vault 2` and on beside something of yours of that name — that leads to it.
  It holds only the disk's path and is removed when the vault locks; one a crash left behind goes at
  the app's next start.
- **In `~/Library/Application Support/Cue Vault/Unsaved/`:** only when a lock could not write into
  the vault file, because it was missing or could not be written, the changes as an encrypted copy
  of the vault file. Cue Vault keeps no other copies of the vault.
- **In Notification Center:** the vault's notices and the notice that a disk tool is not answering,
  which never name a file inside the vault.
- **In the app's preferences (`app.cue.vault`):** where the vault file is and its identifier, **Open
  in Finder After Unlocking** and **Lock Even When Files Are Open**.

The master password and the vault's content are never written anywhere but into the encrypted vault
file, its encrypted copies and the encrypted disk image of an unlocked session. What you delete on
the vault's disk stays in that disk's own Trash and goes with the image when the vault locks.

## Logs

The app logs its work to the macOS system log under `app.cue.vault`. Nothing from inside the vault —
no file name, no content, no password — appears above debug level, which macOS does not keep by
default.

## Links

**About Cue Vault** links to the app's source code and license notice on GitHub; clicking them opens
your browser, whose own privacy policy and GitHub's then apply. The app itself fetches nothing.

## Retention and deletion

**Forget This Vault…** in the app's settings deletes the vault's key and where its file is; the file
and any conflict or emergency copies stay until you delete them.

Deleting the app does not delete what it stored. To remove everything, lock the vault, choose
**Forget This Vault…**, quit the app and delete it, then delete the folder
`~/Library/Application Support/Cue Vault` and the file `~/Library/Preferences/app.cue.vault.plist`.
The vault file itself, and its copies in Google Drive's trash and version history, are yours to keep
or delete.

## Contact

Cue: Vault & View (for Google Drive) is developed by Jaroslav Sazma. Questions about this policy:
apps@sazmovi.cz. To report a security issue, see [SECURITY.md](SECURITY.md).
