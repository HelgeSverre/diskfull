# Diskfull

Shows where your disk space went: package caches, toolchains, simulators,
container and VM disks, model weights, app data and logs. Each row says
whether it is safe to delete. Diskfull knows about 450 tools, and it finds
build output and dependency folders in your projects. It works on macOS and
Linux, with basic support for Windows.

```sh
diskfull               # known locations on this machine
diskfull ~/code        # build output and dependencies of the projects in ~/code
diskfull --safe        # only what is safe to delete
```

![Diskfull showing disk use per category](assets/screenshots/overview.png)

Diskfull never deletes anything. It shows sizes, paths and the cleanup
command of each tool; you run the command.

## Install

With Homebrew on macOS or Linux:

```sh
brew install helgesverre/tap/diskfull
```

Binaries for macOS, Linux and Windows are on the
[releases page](https://github.com/HelgeSverre/diskfull/releases).

To build from source you need [Nim 2.0+](https://nim-lang.org/install.html)
and [just](https://github.com/casey/just).

```sh
git clone https://github.com/HelgeSverre/diskfull.git
cd diskfull
just install
```

This builds Diskfull and installs it to `~/.local/bin`; make sure that
directory is on your `PATH`.

The category icons need a [Nerd Font](https://www.nerdfonts.com/). If your
terminal shows boxes instead of icons, use `--no-icons`.

## Read the tree

Rows are grouped by category, then by tool, then by location. A tool with one
location is shown on a single row. Every level is sorted by size.

```sh
diskfull -c mobile,container -n 3
```

![Locations of the Android SDK and a container VM, with sizes, verdicts and paths](assets/screenshots/locations.png)

The word after the size is the verdict for that location:

| Verdict | Meaning |
| --- | --- |
| `safe` | A cache. The tool recreates it when needed. |
| `check` | Deleting costs a long download or rebuild, or removes something you installed or selected: SDK versions, virtual machines, models. |
| `keep` | Your data: databases, chat history, documents. It cannot be recreated. |

Sizes are the space allocated on disk, as `du` reports it, so a sparse 60 GB
disk image that holds 9 GB counts as 9 GB. A file with several hard links
counts once.

### Explain a row

`-i` (or `--info`) adds what deleting the location costs and, where the tool
has one, the command that cleans it:

```sh
diskfull -c js --info -L 3
```

![JavaScript caches with a note and a cleanup command under each row](assets/screenshots/info.png)

### Choose what to show

Rows smaller than 100 MB are left out and counted in the footer. Change the
threshold with `-m` (or `--min-size`), or show everything with `-a`:

```sh
diskfull -m 1G
diskfull -a
```

`-c` (or `--category`) limits the tree to one or more categories; repeat the
flag or separate names with commas. `-L` (or `--depth`) limits how deep the
tree goes: `-L 1` shows categories, `-L 2` adds tools.

`-f` (or `--filter`) searches by name. It shows every location with the text
in its tool name, title or path, whatever its size, and scans only those:

```sh
diskfull -f junie
```

With a project folder it matches the project path and the kind of output:
`diskfull ~/code -f node_modules`.

Some locations list their largest children: one row per Xcode project in
DerivedData, per installed toolchain, per model. `-n` (or `--items`) sets how
many are listed (5 by default, `-1` for all); the rest are added up in a
`12 more` row.

### List what you can delete

`--safe` keeps only `safe` rows. `--flat` drops the grouping and sorts every
location into one list:

```sh
diskfull --flat --safe -m 3G
```

![A flat list of the largest locations that are safe to delete](assets/screenshots/safe.png)

### Catch-all rows

Folders such as `~/Library/Caches`, `~/Library/Application Support` and
`~/Library/Containers` are in the catalog too. A known tool inside one of them
has its own row, and the catch-all row holds only the rest, with its largest
children listed. An app that Diskfull has no entry for still shows up there
by folder name.

## Scan projects

Give Diskfull one or more directories and it looks for folders that your
tools can recreate: `node_modules`, Cargo and Maven `target`, virtualenvs,
`.next`, `Pods`, `vendor`, Gradle and CMake build trees, and about 130 more.

```sh
diskfull ~/code
```

![Projects with their dependency and build folders, sizes and age](assets/screenshots/projects.png)

A folder with a common name counts only when its project file is next to it:
`target` needs a `Cargo.toml` or `pom.xml`, `vendor` needs a `composer.json`
and an `autoload.php` inside, `build` needs a Gradle, CMake, Flutter or
`package.json` file. A virtualenv is recognized by its `pyvenv.cfg`, whatever
the folder is called. Diskfull does not look inside a folder it has matched,
and it does not follow symlinks.

The last column is when the project was last worked on: the most recent
commit, checkout, staging or fetch in its Git repository, or the newest file
beside the folder when there is no repository. `--older` keeps projects that
have been untouched for at least that many days:

```sh
diskfull ~/code --older 180 --safe
```

![Only the projects untouched for half a year](assets/screenshots/older.png)

`--info` shows the command that recreates each folder.

## Scan speed and the stored scan

Diskfull reads every file below each location. On macOS it uses
`getattrlistbulk`, which returns the type, allocated size and link count of
all entries in a directory with one system call, and it walks directories on
8 threads.

A scan of the known locations is stored for 30 minutes, so running Diskfull
again with other flags is fast. A location is scanned again sooner when
something was added to or removed from its folder. Changes deeper inside show
up after 30 minutes, or with `-r` (or `--refresh`), which scans again. The
footer says how old the stored scan is. Project scans are not stored.

Cloud-only files (iCloud Drive, Dropbox, Google Drive, OneDrive) are counted
as the space they use on this disk. Diskfull does not download them.

## Access

macOS protects some folders, such as Mail, Messages, Safari and the Trash.
Diskfull reports how many locations it could not read instead of showing them
as empty. To include them, give your terminal Full Disk Access in System
Settings → Privacy & Security. A few system folders are readable only by
root; `sudo diskfull` includes those.

## Limits

- Files that share blocks as APFS clones are counted in full each, as in
  `du`. Bun's cache and copies made with `cp -c` are common cases.
- Space held by local Time Machine and APFS snapshots is not listed; no
  file path holds it.
- A project folder is matched by name and project file. Diskfull does not ask
  Git whether files inside it are tracked, so rows marked `check` (`build`,
  `dist`, `out`) can hold files you wrote.
- On Windows, sizes are file lengths rather than allocated space, and hard
  links are counted per link.

## All flags

```text
diskfull [options]           known locations on this machine
diskfull [options] <dir>...  build output and dependencies of the projects in <dir>
```

| Flag | Effect | Environment variable |
| --- | --- | --- |
| `-c`, `--category <name>` | Show only this category; repeat or separate with commas. Without a name, lists the categories | — |
| `-f`, `--filter <text>` | Show only what has this text in its name or path, whatever its size unless `-m` is given | — |
| `-m`, `--min-size <size>` | Hide rows smaller than this, such as `500M` or `2G` (default `100M`) | `DISKFULL_MIN_SIZE=<size>` |
| `-a`, `--all` | Show every row and every child row | — |
| `-L`, `--depth <n>` | Limit tree depth; `-1` means unlimited | `DISKFULL_DEPTH=<n>` |
| `-n`, `--items <n>` | Child rows per location; `-1` means all (default `5`) | `DISKFULL_ITEMS=<n>` |
| `-s`, `--safe` | Show only what is safe to delete | — |
| `-i`, `--info` | Explain each row and show its cleanup command, if any | — |
| `--flat` | One sorted list instead of a tree | — |
| `--older <days>` | Projects untouched for at least this many days | — |
| `--json` | Machine-readable output | — |
| `-r`, `--refresh` | Scan again instead of using the stored scan | — |
| `--list` | List the catalog without scanning | — |
| `-j`, `--threads <n>` | Scanner threads (default `8`, or the number of cores if lower) | — |
| `--icons` | Show Nerd Font icons (default) | `DISKFULL_ICONS=1` |
| `--no-icons` | Hide Nerd Font icons | `DISKFULL_ICONS=0` |
| `--color <when>` | `auto` (default), `always`, or `never` | `DISKFULL_COLOR=<when>` |
| `--no-color` | Same as `--color=never` | `DISKFULL_COLOR=never` or nonempty `NO_COLOR` |
| `--theme <name>` | Choose the starting color for the depth gradient | `DISKFULL_COLOR_THEME=<name>` |
| `--completions <shell>`, `--completion <shell>` | Generate Zsh, Bash, Fish, or Nushell completions | — |
| `-h`, `--help` | Show help | — |
| `-v`, `--version` | Show the installed version | — |

A dash means the flag has no environment equivalent. Explicit flags override
the environment. Boolean variables accept `1/0`, `true/false`, `yes/no`, or
`on/off`, without regard to case. Colors follow this order: explicit flags,
then a nonempty `NO_COLOR`, then `DISKFULL_COLOR`, then `auto`.

Categories: `system`, `mobile`, `ide`, `js`, `lang`, `runtime`, `build`,
`container`, `vm`, `ai`, `db`, `devops`, `cloud`, `browser`, `app`, `media`,
`game`, `backup`, `misc`.

Themes are `blue`, `purple`, `green`, `red`, `orange`, `yellow`, and
`rainbow` (default). Without icons and colors the output is plain text:

```sh
diskfull -c lang -L 3 --no-icons --no-color
```

![A plain tree without icons or colors](assets/screenshots/plain.png)

## JSON

`--json` prints the same rows as the tree, with sizes in bytes:

```sh
diskfull --json --safe | jq -r '.rows[].children[] | "\(.bytes)\t\(.name)"'
```

Each row has `name`, `bytes` and `files`, and where they apply `detail`,
`verdict`, `access`, `age`, `paths`, `note`, `clean` and `children`. The
top level has `bytes`, `safeBytes`, `files`, `seconds` and `rows`.

## Shell completions

Generate completions with `diskfull --completions <shell>`.

For Zsh, save the script as `_diskfull` in a directory on your `fpath`. If
you use `~/.zsh/completions`:

```sh
mkdir -p ~/.zsh/completions
diskfull --completions zsh > ~/.zsh/completions/_diskfull
```

Add that directory to `fpath` before your existing `compinit` call. If your
shell has no completion setup yet, add these lines to `~/.zshrc`:

```sh
fpath=(~/.zsh/completions $fpath)
autoload -Uz compinit
compinit
```

For Bash, load it in your shell configuration:

```sh
eval "$(diskfull --completions bash)"
```

For Fish:

```sh
mkdir -p ~/.config/fish/completions
diskfull --completions fish > ~/.config/fish/completions/diskfull.fish
```

For Nushell, save and load the generated module:

```nu
diskfull --completions nu | save --force diskfull-completions.nu
use ./diskfull-completions.nu *
```

Regenerate saved completion files after upgrading to pick up new flags.

## Add your own locations

The catalog is plain text in [`catalog/`](catalog). `diskfull --list` prints
it. Diskfull also reads every `*.cat` file in `~/.config/diskfull/`, so you
can add a location without rebuilding:

```text
[mytool] My Tool
cat = build
about = One sentence about the tool.

  @ Download cache
  kind = cache
  safe = yes
  note = Downloaded again on the next build.
  clean = mytool cache clean
  mac = ~/Library/Caches/MyTool
  linux = {cache}/mytool
  win = %LOCALAPPDATA%\MyTool\Cache
  each = true
```

| Key | Meaning |
| --- | --- |
| `cat` | Category of the tool |
| `safe` | `yes`, `caution` or `no`; shown as `safe`, `check` and `keep` |
| `note`, `clean` | Shown by `--info` |
| `mac`, `linux`, `win` | A path on that platform; repeat the key for more paths |
| `each` | `true` lists the child folders as rows |

In a path, `~` is the home directory, and `{cache}`, `{data}`, `{config}`
and `{state}` are the XDG directories. `$VAR` is an environment variable; the
path is skipped when the variable is not set. `*` matches any part of one
folder name. A path that does not exist is skipped.

A block whose id starts with `project:` is a rule for the project scan:

```text
[project:mytool-out] My Tool output
dir = out
marker = mytool.toml
safe = yes
regen = mytool build
```

`dir` is the folder name; a name with slashes, such as
`storage/framework/cache`, is a path from the project folder. `marker` is a
file that must exist beside the folder, and `inside` is one that must exist
in it. Repeated lines are alternatives, `a+b` requires both, and a trailing
`/` requires a folder. `dir = *` with an `inside` line matches any folder
that contains that file.

## Build from source

```sh
just test        # all test suites
just build       # optimized binary at bin/diskfull
just run         # build and scan this machine
just bump patch  # bump the version, tag, and push a release from main
```

The code uses Nim's standard library. `diskfull/scan.nim` is the parallel
scanner, `diskfull/dirlist.nim` lists a directory on each platform,
`diskfull/catalog.nim` reads the catalog, `diskfull/report.nim` turns results
into rows, and `diskfull/render.nim` draws them.

To recreate the README screenshots on macOS, install
[VHS](https://github.com/charmbracelet/vhs) and JetBrainsMono Nerd Font,
build Diskfull, and run `bash scripts/screenshots.sh`. The script builds a
temporary example home directory out of APFS clones, so it shows realistic
sizes while using about 1 GB, and captures real terminal output.
`bash scripts/screenshots.sh --shell` opens a shell in that example home.
