# AptSourcesCtl

A KDE/Qt 6 control panel for viewing and editing APT configuration on Debian
(Trixie and later): **sources** (both one-line `.list` and deb822 `.sources`),
**keyrings** and **pinning** (`preferences.d`).

Written in [Nim](https://nim-lang.org) with [seaqt](https://github.com/seaqt/nim-seaqt) Qt Widgets bindings.

## Motivation/About

I have previously used apt/sources as a data source while learning or tinkering with new programming languages or UI tools, mostly as a view-only resource.
This is an exercise in learning Nim and Qt, where I will go further and include updates to sources and managing keyrings.
This tool appears to be safe to use on live sources, but my testing has mostly been done in sandbox mode (see instructions below).
Before writing file changes the originals are backed up automatically, so it is easy to restore from changes.

## Design

- `src/core/` — UI-free library. Parsers keep files **byte-for-byte** intact
  (comments, spacing, field order); edits rewrite only the touched lines.
- `src/gui/` — seaqt Qt 6 Widgets front end (runs as the user).
- `src/aptsourcesctl_helper.nim` — small privileged helper run via `pkexec`;
  re-validates paths (only `sources.list`, `sources.list.d/`, `preferences`,
  `preferences.d/`), backs up, then atomically writes files under `/etc/apt`.

### Pages

**Repos** — lists every repository from `sources.list`, `sources.list.d/*.list`
and deb822 `*.sources` files. Filter, enable/disable and edit entries, or
translate a one-line `.list` file into deb822 format.

![Repos page](docs/images/Screenshot_Repos.png)

**Keys** — shows the keyrings used by APT and which sources reference them
(`Signed-By`), with key details inspected via `gpg`.

![Keys page](docs/images/Screenshot_Keys.png)

**Pinning** — views and edits APT preferences (`preferences` and
`preferences.d/`): package pins, origins/releases and priorities.

![Pinning page](docs/images/Screenshot_Pinning.png)

**Diag** — diagnostics and health checks across the configuration, such as
duplicate sources, missing or unused keyrings, and malformed entries.

![Diag page](docs/images/Screenshot_Diag.png)

### Pending changes

Edits made on any page are not written straight to disk. They are held in
memory as pending modifications, and the bottom bar shows how many are
unsaved. From there you can:

- **Review Diff...** — open a unified diff of every affected file, comparing
  the original on disk with the pending version.
- **Revert** — discard all pending changes and return to the on-disk state.
- **Apply Changes** — after confirmation, pass the pending writes to the
  privileged helper (via `pkexec`), which backs up and then writes the files.

## Backups

Before any file is overwritten or deleted, the helper copies its current
version into a timestamped folder that mirrors the original path:

```
/var/backups/aptsourcesctl/2026-12-03T19-05-51/etc/apt/sources.list.d/debian.sources
```

- The 10 most recent backup sets are kept; older ones are deleted automatically.
- If the backup cannot be made, nothing is changed.
- To restore, copy a file back as root, e.g.
  `sudo cp -a /var/backups/aptsourcesctl/<set>/etc/apt/sources.list /etc/apt/`.
- **Backups are not removed when the package is uninstalled** (`apt remove`
  or `apt purge`). Delete `/var/backups/aptsourcesctl` manually if you no
  longer need them.

## Requirements

```sh
sudo apt install qt6-base-dev qt6-base-private-dev gpg pkexec   # Qt headers, key inspection, elevation
choosenim stable                                                # Nim >= 2.2
```

## Development & Usage

```sh
nimble build         # build aptsourcesctl and aptsourcesctl_helper
nimble test          # run all test suites (core + gui state + headless launch)
nimble dump          # print what the core sees on this system
./aptsourcesctl      # launch the Qt 6 system settings control panel
```

Set `APTSOURCESCTL_ROOT=/some/dir` (or pass `--root=<dir>`) to operate on a sandbox copy of `/etc/apt` (e.g. `tests/fixtures/root`). Backups then go to `<dir>/var/backups/aptsourcesctl`.

## Licence

GPL-3.0-or-later — see [LICENSE](LICENSE).

## Install from .deb

Download `aptsourcesctl_<version>_<arch>.deb` from the
[Releases](https://github.com/LesF/AptSourcesCtl/releases) page, then:

```sh
sudo apt install ./aptsourcesctl_*.deb
```

Uninstalling (`sudo apt remove aptsourcesctl`) leaves the backups in
`/var/backups/aptsourcesctl` — see [Backups](#backups).

To build it yourself (needs Nim >= 2.2 on `PATH`):

```sh
sudo apt install build-essential debhelper devscripts lintian qt6-base-dev qt6-base-private-dev
tools/build-deb.sh            # result lands in ../
```
