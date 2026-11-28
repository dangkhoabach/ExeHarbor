# Security policy

## Reporting a vulnerability

Please report security issues privately, not in a public issue:

- **GitHub:** Security tab → **Report a vulnerability** on this repository, or
- **Contact form** on [dangkhoabach.vn](https://dangkhoabach.vn), asking for a private channel.

Include the app version (About ExeHarbor), your macOS version and the steps to reproduce. You
will get a reply within a week. Please give a fix the chance to ship before you disclose the
issue publicly.

## Supported versions

Only the latest release gets security fixes. It reaches you through **Check for Updates…**, or
download it from [apps.dangkhoabach.vn/exeharbor](https://apps.dangkhoabach.vn/exeharbor).

## What ExeHarbor does and does not protect

A Windows program runs with your user's rights. Wine is a compatibility layer, not a sandbox: a
malicious Windows program can read and change your files and use the network. ExeHarbor says so
before a file first runs. It does not scan files for malware.

In scope:

- **Downloads:** the engine or a component used without its pinned SHA-256 matching (engine,
  Wine Mono, Wine Gecko, 7-Zip), without the engine's loader being signed by the pinned Developer
  ID team, or a Microsoft package accepted from another server or publisher.
- **Shortcuts:** a program shortcut (`~/Applications/ExeHarbor/*.app`) that can be made to run
  something other than the program it was made for, by anything but editing it by hand.
- **Updates:** installing an update that is not signed with the release key.
- **Diagnostic reports:** a report that keeps your home folder or user name.

Out of scope:

- What a Windows program does once it runs (see above).
- A Mac that is already compromised, or someone using it while it is unlocked.
- Bugs in the engine itself: report those to [Mach9](https://github.com/athei/mach9) or Wine.
