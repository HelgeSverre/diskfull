# Changelog

## Unreleased

- New flag `-f`, `--filter <text>`: shows only what has the text in its name
  or path, whatever its size. `diskfull -f junie` scans nothing else. It also
  works with a project folder and with `--list`.
- A stored location is scanned again when something was added to or removed
  from its folder, and deleted wildcard matches are left out, so a cleanup
  shows up without `-r`.
- Child rows that share a name show their paths, and `--json` gives the path
  of every child row.
- Junie CLI versions: the note names Junie's own updater, not Toolbox.

## 0.1.8

- New location: the command-line trash at `~/.local/share/Trash` on macOS,
  which Finder does not show or empty.
- New tools: AgentsView, SidePulse and Unsloth Studio.
- Folders in `~/.local/share` (macOS) and `~/.local/state` (macOS and Linux)
  that no entry covers are listed in a catch-all row.

## 0.1.7

- Filtered runs (`--safe`, `-c`) no longer resolve the paths of locations
  that cannot touch the ones shown. `diskfull -c js -r` skips the temp
  folder listing: its preparation step drops from about 3 s to under 0.1 s.
- Wildcard paths are listed with one directory read and no per-entry checks,
  and stored runs skip resolving paths that are already stored.
- A filtered `--refresh` keeps the wildcard matches it did not list again.

## 0.1.6

- Project scan: the build tools inside a Unity editor install
  (`PlaybackEngines`) are no longer reported as project output.

## 0.1.5

- Project scan: `--older` and `--safe` search first and size only the
  directories they can show. `--older 180` on a large code folder reads a
  few percent of the files it read before.
- Project scan: a directory given twice, or inside another one, is searched
  once.
- A stored scan also holds file locations, so its totals no longer drift
  when a log grows between two runs.
- `--refresh` with `--safe` or `-c` keeps the stored rows it did not scan.
- `--list --safe` lists only the safe locations.

## 0.1.4

- `--safe` and `-c` scan only the locations they can show; the sizes are the
  same as in a full scan.
- The stored scan keeps a time per location, so a filtered run and a full run
  share it, and it remembers what each wildcard path matched. A repeat run no
  longer lists large directories such as a temp folder with 100 000 entries.

## 0.1.3

- `-c` without a name lists the categories and how many tools each has.

## 0.1.2

- Linux binaries are static, so they run on any distribution. The earlier
  ones needed glibc 2.38 and did not start on Ubuntu 22.04 or Debian 12.

## 0.1.1

- Windows: directories are listed with `FindFirstFileEx`, so no file is
  opened to read its size. A warm catalog scan of a fresh Windows Server
  takes half the time.
- Windows: projects below paths longer than 260 characters are found.

## 0.1.0

- Catalog scan: about 450 tools and 1000 locations on macOS, Linux and
  Windows, grouped by category, each with a verdict (`safe`, `check`,
  `keep`), a note and the tool's cleanup command.
- Project scan (`diskfull <dir>`): about 140 rules for dependency folders, build
  output and caches, with the age of each project.
- Parallel scanner; `getattrlistbulk` on macOS. Sizes are allocated space,
  hard links count once, mount points are not crossed, cloud-only files are
  not downloaded.
- Catch-all rows for unknown apps in the caches, application support and
  container folders.
- The catalog scan is stored for 30 minutes; `--refresh` scans again.
- `--info`, `--flat`, `--safe`, `--older`, `--json`, `--list`, shell
  completions, and personal catalog files in the config directory.
