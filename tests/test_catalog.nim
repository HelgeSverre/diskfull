import std/unittest
import diskfull/catalog

const Sample = """
# comment
[npm] npm
cat = js
about = Node package manager.

  @ Download cache (_cacache)
  kind = cache
  safe = yes
  note = Downloaded again when needed.
  clean = npm cache clean --force
  mac = ~/.npm/_cacache     # default
  linux = ~/.npm/_cacache
  win = %LOCALAPPDATA%\npm-cache
  each = true
  src = https://docs.npmjs.com

  @ Global packages
  safe = caution
  mac = /opt/homebrew/lib/node_modules
  mac = $NPM_CONFIG_PREFIX/lib/node_modules

[weird] Tool
cat = nonsense

  @ Data
  safe = no
  mac = ~/Library/C# Stuff

[project:cargo-target] Cargo target dir
eco = rust
dir = target
marker = Cargo.toml
safe = yes
regen = cargo build

## NOTES
[ignored] Never parsed
"""

const BuiltIn = [
  staticRead("../catalog/system.cat"), staticRead("../catalog/languages.cat"),
  staticRead("../catalog/infra.cat"), staticRead("../catalog/apps.cat"),
  staticRead("../catalog/legacy.cat"), staticRead("../catalog/projects.cat")]

suite "catalog":
  test "tools, locations and platform paths":
    var cat: Catalog
    parseCatalog(Sample, cat, "mac")
    check cat.tools.len == 2
    let npm = cat.tools[0]
    check npm.id == "npm"
    check npm.cat == "js"
    check npm.locations.len == 2
    check npm.locations[0].title == "Download cache"
    check npm.locations[0].detail == "_cacache"
    check npm.locations[0].safe == sYes
    check npm.locations[0].each
    check npm.locations[0].paths == @["~/.npm/_cacache"]
    check npm.locations[0].clean == "npm cache clean --force"
    check npm.locations[1].safe == sCaution
    check npm.locations[1].paths.len == 2

  test "other platforms keep only their own paths":
    var cat: Catalog
    parseCatalog(Sample, cat, "win")
    check cat.tools[0].locations[0].paths == @["%LOCALAPPDATA%\\npm-cache"]
    check cat.tools[0].locations[1].paths.len == 0

  test "unknown category falls back and # inside a name is kept":
    var cat: Catalog
    parseCatalog(Sample, cat, "mac")
    check cat.tools[1].cat == "misc"
    check cat.tools[1].locations[0].safe == sNo
    check cat.tools[1].locations[0].paths == @["~/Library/C# Stuff"]

  test "project rules":
    var cat: Catalog
    parseCatalog(Sample, cat, "mac")
    check cat.rules.len == 1
    check cat.rules[0].id == "cargo-target"
    check cat.rules[0].dirs == @["target"]
    check cat.rules[0].markers == @["Cargo.toml"]
    check cat.rules[0].regen == "cargo build"

  test "blocks sharing an id merge":
    var cat: Catalog
    parseCatalog("[a] A\n  @ One\n  mac = /x/one\n[a] A again\n  @ Two\n  mac = /x/two\n", cat, "mac")
    mergeDuplicates(cat)
    check cat.tools.len == 1
    check cat.tools[0].locations.len == 2

  test "the built-in catalog parses on every platform":
    for key in ["mac", "linux", "win"]:
      var cat: Catalog
      for text in BuiltIn: parseCatalog(text, cat, key)
      mergeDuplicates(cat)
      check cat.tools.len > 300
      check cat.rules.len > 100
      var withPaths = 0
      for t in cat.tools:
        check t.name.len > 0
        for l in t.locations:
          check l.title.len > 0
          if l.paths.len > 0: inc withPaths
      check withPaths > 150
      for r in cat.rules:
        check r.dirs.len > 0

suite "filter":
  test "matches tool, location and path without regard to case":
    var cat: Catalog
    parseCatalog("""
[toolbox] JetBrains Toolbox
cat = ide
  @ Junie CLI versions (all)
  mac = ~/.local/share/junie/versions
  @ Logs
  mac = ~/Library/Logs/Toolbox
""", cat, "mac")
    let tool = cat.tools[0]
    check matches(tool, tool.locations[0], "JUNIE")
    check not matches(tool, tool.locations[1], "junie")
    check matches(tool, tool.locations[1], "jetbrains")
    check matches(tool, tool.locations[1], "library/logs")
