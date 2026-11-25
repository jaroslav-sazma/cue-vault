# Security policy

## Reporting a vulnerability

Report privately through GitHub's **Security → Report a vulnerability** on this repository, which
opens a private advisory only the maintainer can see. If that is not available to you, email
apps@sazmovi.cz instead. Please do not open a public issue for a vulnerability, and never send a
vault file you care about or its password.

Useful in a report: the app's version (**About Cue Vault**), the macOS version, and the shortest
sequence of steps that shows the problem. A proof of concept is welcome but not required — a clear
description of the mechanism is enough to start.

Cue: Vault & View (for Google Drive) is a one-person project maintained in spare time, with no
security team behind it. Reports are handled on a best-effort basis: there is no promised response
time, no paid bounty and no guaranteed patch window. A fix lands as soon as the maintainer can make
one, and the advisory is published once it ships.

Supported: the latest release. Older versions receive no fixes.

## What the app is, in security terms

Cue: Vault & View (for Google Drive) keeps the user's vault: one file, encrypted under a key that
only the master password unwraps, which the app reads and writes on the Mac's disk and which Google
Drive's own app syncs if the user keeps it there. Unlocked, the vault is an encrypted disk image
made for that unlock, whose key exists only in the app's memory, mounted in a folder only the user's
account can open. The app has no accounts, no server of its own and no analytics, and it opens no
connection to the internet. It is not App Sandboxed, because it creates, attaches, mounts and ejects
that image with macOS's disk tools and unmounts it itself; before every change to a disk, it checks
that the disk is the image it made.

The vault protects its content against anyone who gets into the cloud account or holds a copy of the
file without the master password, against someone at the Mac who cannot pass Touch ID or the Mac's
password, against the Mac's other accounts while it is unlocked, and, once the password is changed,
against the old one. It does not protect against whoever knows the Mac's password, against malware
on the Mac or an administrator acting as root while the vault is unlocked, or against the copies
apps make of files opened from it.

Where to read more:

- the vault's file format is specified in the launcher's [`docs/vault-format.md`][vault-format],
  with its reference script and test vectors beside it;
- the Mac's side — what it stores, how it is signed, how the vault is kept, how the app keeps to its
  own disk and the risks that remain — is in this repository's
  [`docs/security.md`](docs/security.md);
- the phone's side, which opens the same file read-only, is reviewed in the launcher's
  [`docs/security-audit.md`][audit].

[vault-format]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/vault-format.md
[audit]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/security-audit.md
