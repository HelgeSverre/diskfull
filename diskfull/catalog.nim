## The catalog of known disk-space locations.
##
## Catalog files are plain text, one block per tool:
##
##   [tool-id] Display Name
##   cat = lang
##   about = One sentence about the tool.
##
##     @ Location title
##     kind = cache
##     safe = yes
##     note = What deleting it costs.
##     clean = tool cache clean
##     mac = ~/Library/Caches/Tool
##     linux = {cache}/tool
##     win = %LOCALAPPDATA%\Tool\Cache
##     each = true
##
## Only the path keys of the running platform are kept.

import std/[strutils, tables]

type
  Safety* = enum
    sYes = "yes"          ## regenerated automatically
    sCaution = "caution"  ## costly to rebuild, or holds chosen content
    sNo = "no"            ## user data

  Location* = object
    title*: string
    detail*: string       ## parenthetical part of the title
    kind*: string
    safe*: Safety
    note*: string
    clean*: string
    paths*: seq[string]   ## unexpanded, for this platform
    each*: bool           ## list children as rows of their own

  Tool* = object
    id*: string
    name*: string
    cat*: string
    about*: string
    locations*: seq[Location]

  Category* = object
    id*: string
    label*: string
    icon*: string

  ProjectRule* = object
    id*: string
    name*: string
    eco*: string
    dirs*: seq[string]
    markers*: seq[string]
    inside*: seq[string]
    safe*: Safety
    regen*: string
    note*: string

  Catalog* = object
    tools*: seq[Tool]
    rules*: seq[ProjectRule]
    skipDirs*: seq[string]

const Categories* = [
  Category(id: "system", label: "System", icon: "\u{F179}"),
  Category(id: "mobile", label: "Mobile", icon: "\u{F10B}"),
  Category(id: "ide", label: "Editors", icon: "\u{F121}"),
  Category(id: "js", label: "JavaScript", icon: "\u{E718}"),
  Category(id: "lang", label: "Languages", icon: "\u{F1C9}"),
  Category(id: "runtime", label: "Runtimes", icon: "\u{F085}"),
  Category(id: "build", label: "Build tools", icon: "\u{F0AD}"),
  Category(id: "container", label: "Containers", icon: "\u{F1B2}"),
  Category(id: "vm", label: "Virtual machines", icon: "\u{F108}"),
  Category(id: "ai", label: "AI", icon: "\u{F2DB}"),
  Category(id: "db", label: "Databases", icon: "\u{F1C0}"),
  Category(id: "devops", label: "DevOps", icon: "\u{F0C2}"),
  Category(id: "cloud", label: "Cloud sync", icon: "\u{F0C2}"),
  Category(id: "browser", label: "Browsers", icon: "\u{F0AC}"),
  Category(id: "app", label: "Apps", icon: "\u{F2D0}"),
  Category(id: "media", label: "Media", icon: "\u{F001}"),
  Category(id: "game", label: "Games", icon: "\u{F11B}"),
  Category(id: "backup", label: "Backups", icon: "\u{F1DA}"),
  Category(id: "misc", label: "Other", icon: "\u{F07B}"),
]

const PlatformKey* =
  when defined(macosx): "mac"
  elif defined(windows): "win"
  else: "linux"

proc categoryIndex*(id: string): int =
  for i, c in Categories:
    if c.id == id: return i
  Categories.high

proc normalCategory(id: string): string =
  case id
  of "backups": "backup"
  of "games": "game"
  of "editor", "editors": "ide"
  of "vms": "vm"
  else:
    for c in Categories:
      if c.id == id: return id
    "misc"

proc parseSafety(v: string): Safety =
  case v.toLowerAscii
  of "yes", "safe", "true": sYes
  of "no", "keep", "false": sNo
  else: sCaution

proc stripComment(line: string): string =
  ## A `#` after whitespace starts a comment.
  result = line
  var i = 0
  while i < result.len:
    if result[i] == '#' and (i == 0 or result[i - 1] in {' ', '\t'}):
      result.setLen(i)
      break
    inc i
  result = result.strip(leading = false)

proc splitTitle(raw: string, title, detail: var string) =
  let open = raw.find(" (")
  if open > 0 and raw.endsWith(")"):
    title = raw[0 ..< open]
    detail = raw[open + 2 ..< raw.len - 1]
  else:
    title = raw

proc parseCatalog*(text: string, cat: var Catalog, platformKey = PlatformKey) =
  ## Adds the tools and project rules in `text` to `cat`. Unknown keys are
  ## ignored so newer catalog files stay readable.
  type Section = enum secNone, secTool, secRule
  var section = secNone
  var inLocation = false
  for raw in text.splitLines:
    if raw.startsWith("## "): break
    let line = stripComment(raw)
    let t = line.strip()
    if t.len == 0: continue
    if t[0] == '[':
      let close = t.find(']')
      if close < 0: continue
      let id = t[1 ..< close].strip()
      let name = t[close + 1 .. ^1].strip()
      inLocation = false
      if id.startsWith("project:"):
        section = secRule
        cat.rules.add ProjectRule(id: id[8 .. ^1], name: name, safe: sYes)
      else:
        section = secTool
        var tool = Tool(id: id, cat: "misc")
        var extra: string
        splitTitle(name, tool.name, extra)
        cat.tools.add tool
      continue
    if section == secNone: continue
    if t[0] == '@':
      if section == secTool:
        var loc = Location(kind: "data", safe: sCaution)
        splitTitle(t[1 .. ^1].strip(), loc.title, loc.detail)
        cat.tools[^1].locations.add loc
        inLocation = true
      continue
    let eq = t.find('=')
    if eq <= 0: continue
    let key = t[0 ..< eq].strip()
    let value = t[eq + 1 .. ^1].strip()
    if value.len == 0: continue
    if section == secRule:
      template rule: untyped = cat.rules[^1]
      case key
      of "eco": rule.eco = value
      of "dir": rule.dirs.add value
      of "marker": rule.markers.add value
      of "inside": rule.inside.add value
      of "safe": rule.safe = parseSafety(value)
      of "regen": rule.regen = value
      of "note": rule.note = value
      else: discard
    elif inLocation:
      template loc: untyped = cat.tools[^1].locations[^1]
      case key
      of "kind": loc.kind = value
      of "safe": loc.safe = parseSafety(value)
      of "note": loc.note = value
      of "clean": loc.clean = value
      of "each": loc.each = value.toLowerAscii in ["true", "yes", "1"]
      else:
        if key == platformKey: loc.paths.add value
    else:
      case key
      of "cat": cat.tools[^1].cat = normalCategory(value)
      of "about": cat.tools[^1].about = value
      else: discard

proc matches*(tool: Tool, loc: Location, text: string): bool =
  ## Whether `text` occurs in the tool's name or in the location's title or
  ## paths, without regard to case.
  let t = text.toLowerAscii
  for s in [tool.id, tool.name, loc.title, loc.detail]:
    if t in s.toLowerAscii: return true
  for p in loc.paths:
    if t in p.toLowerAscii: return true

proc parseSkipList*(text: string, cat: var Catalog) =
  for raw in text.splitLines:
    let t = stripComment(raw).strip()
    if t.len > 0: cat.skipDirs.add t

proc mergeDuplicates*(cat: var Catalog) =
  ## Later blocks with an id already seen add their locations to the first.
  var seen: Table[string, int]
  var merged: seq[Tool]
  for tool in cat.tools:
    if tool.id in seen:
      merged[seen[tool.id]].locations.add tool.locations
    else:
      seen[tool.id] = merged.len
      merged.add tool
  cat.tools = merged
