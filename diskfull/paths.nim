## Turns catalog path templates into real paths on this machine.
##
##   ~            home directory
##   $VAR ${VAR}  environment variable; the path is dropped when it is unset
##   %VAR%        the same, Windows style
##   {cache} {data} {config} {state}   XDG base directories
##   {tmp}        the per-user temporary directory
##   *            wildcard inside one path segment

import std/[os, strutils, tables, times]
when defined(posix):
  import std/posix
import ./scan

const MaxGlobResults = 4096

type
  DirEntryKind = enum
    dekOther, dekDir, dekUnknown

  DirListing = ref seq[tuple[name: string, kind: DirEntryKind]]

var listings: Table[string, DirListing]

type GlobMemo* = Table[string, tuple[taken: int64, paths: seq[string]]]

var globMemo*: GlobMemo
  ## What each wildcard pattern matched and when it was listed. Filled from
  ## the stored scan, so a second run does not list large directories again
  ## (a temp folder can hold 100 000 entries).

proc xdg(variable, fallback: string): string =
  let v = getEnv(variable)
  if v.len > 0 and v.isAbsolute: v else: getHomeDir() / fallback

proc baseDir(token: string): string =
  when defined(windows):
    case token
    of "cache", "state": getEnv("LOCALAPPDATA")
    of "data", "config": getEnv("APPDATA")
    of "tmp": getTempDir()
    else: ""
  else:
    case token
    of "cache": xdg("XDG_CACHE_HOME", ".cache")
    of "data": xdg("XDG_DATA_HOME", ".local/share")
    of "config": xdg("XDG_CONFIG_HOME", ".config")
    of "state": xdg("XDG_STATE_HOME", ".local/state")
    of "tmp": getTempDir()
    else: ""

proc substitute*(tmpl: string, ok: var bool): string =
  ## Replaces variables and tokens. `ok` turns false when a variable is unset.
  ok = true
  var i = 0
  if tmpl == "~" or tmpl.startsWith("~/") or tmpl.startsWith("~\\"):
    result.add getHomeDir().strip(leading = false, chars = {'/', '\\'})
    i = 1
  while i < tmpl.len:
    let c = tmpl[i]
    if c == '$' and i + 1 < tmpl.len and (tmpl[i + 1] == '{' or tmpl[i + 1] in IdentStartChars):
      var name: string
      if tmpl[i + 1] == '{':
        let close = tmpl.find('}', i)
        if close < 0:
          ok = false
          return
        name = tmpl[i + 2 ..< close]
        i = close + 1
      else:
        var j = i + 1
        while j < tmpl.len and tmpl[j] in IdentChars: inc j
        name = tmpl[i + 1 ..< j]
        i = j
      let v = getEnv(name)
      if v.len == 0:
        ok = false
        return
      result.add v.strip(leading = false, chars = {'/', '\\'})
    elif c == '%':
      let close = tmpl.find('%', i + 1)
      if close < 0:
        result.add c
        inc i
        continue
      let v = getEnv(tmpl[i + 1 ..< close])
      if v.len == 0:
        ok = false
        return
      result.add v.strip(leading = false, chars = {'/', '\\'})
      i = close + 1
    elif c == '{':
      let close = tmpl.find('}', i)
      let dir = if close > 0: baseDir(tmpl[i + 1 ..< close]) else: ""
      if dir.len == 0:
        ok = false
        return
      result.add dir.strip(leading = false, chars = {'/', '\\'})
      i = close + 1
    else:
      result.add c
      inc i

proc pathExistsFollow(p: string): bool {.inline.} =
  when defined(posix):
    var st: Stat
    stat(p.cstring, st) == 0
  else:
    fileExists(p) or dirExists(p)

proc pathExistsAny(p: string): bool {.inline.} =
  when defined(posix):
    var st: Stat
    lstat(p.cstring, st) == 0
  else:
    fileExists(p) or dirExists(p) or symlinkExists(p)

proc listDirFast(prefix: string): DirListing =
  new(result)
  when defined(posix):
    let dir = if prefix.len == 0: "/" else: prefix
    let d = opendir(dir.cstring)
    if d == nil: return
    while true:
      let ent = readdir(d)
      if ent == nil: break
      let np = cast[cstring](addr ent.d_name)
      let nl = np.len
      if nl == 0 or (np[0] == '.' and (nl == 1 or (nl == 2 and np[1] == '.'))): continue
      var name = newString(nl)
      copyMem(addr name[0], np, nl)
      let kind =
        if ent.d_type == DT_DIR.int8: dekDir
        elif ent.d_type == DT_LNK.int8 or ent.d_type == DT_UNKNOWN.int8: dekUnknown
        else: dekOther
      result[].add (move(name), kind)
    discard closedir(d)
  else:
    try:
      for kind, name in walkDir(prefix, relative = true):
        result[].add (name, if kind in {pcDir, pcLinkToDir}: dekDir else: dekOther)
    except CatchableError:
      discard

proc expandGlob(prefix: string, segments: seq[string], at: int, found: var seq[string]) =
  if found.len >= MaxGlobResults: return
  if at == segments.len:
    if pathExistsAny(prefix): found.add prefix
    return
  let seg = segments[at]
  if '*' notin seg:
    expandGlob(prefix & DirSep & seg, segments, at + 1, found)
    return
  # Several templates share a wildcard parent; list each directory once.
  var entries = listings.getOrDefault(prefix)
  if entries == nil:
    entries = listDirFast(prefix)
    listings[prefix] = entries
  let isLast = at == segments.len - 1
  for e in entries[]:
    if not wildMatch(seg, e.name): continue
    let child = prefix & DirSep & e.name
    if isLast:
      found.add child
      if found.len >= MaxGlobResults: return
    elif e.kind == dekDir or (e.kind == dekUnknown and dirExists(child)):
      expandGlob(child, segments, at + 1, found)

proc staticPrefix*(tmpl: string, ok: var bool): string =
  ## Substituted path up to the parent of the first wildcard segment, or the
  ## whole path when there is no wildcard.
  var p = substitute(tmpl, ok)
  if not ok or not p.isAbsolute:
    ok = false
    return ""
  when defined(windows):
    p = p.replace('/', '\\')
  let star = p.find('*')
  if star < 0: return p
  let sep = p.rfind(DirSep, last = star)
  if sep <= 0:
    when defined(windows): p[0 ..< min(2, p.len)]
    else: "/"
  else:
    p[0 ..< sep]

proc expandPath*(tmpl: string): seq[string] =
  ## Every existing path the template names. Wildcards may match many.
  var ok: bool
  var p = substitute(tmpl, ok)
  if not ok or not p.isAbsolute: return
  when defined(windows):
    p = p.replace('/', '\\')
  if '*' notin p:
    if pathExistsFollow(p): result.add p
    return
  if p in globMemo:
    # A match may have been deleted since it was stored.
    for match in globMemo[p].paths:
      if pathExistsAny(match): result.add match
    return
  let parts = p.split({'/', '\\'})
  when defined(windows):
    expandGlob(parts[0], parts[1 .. ^1], 0, result)
  else:
    expandGlob("", parts[1 .. ^1], 0, result)
  globMemo[p] = (getTime().toUnix, result)

var homeForms: seq[string]

proc tildePath*(p: string): string =
  ## Shortens the home directory to `~` for display. The home directory is
  ## recognised under its resolved name too (/var is /private/var on macOS).
  if homeForms.len == 0:
    let home = getHomeDir().strip(leading = false, chars = {'/', '\\'})
    homeForms.add home
    try:
      let real = expandFilename(home)
      if real != home: homeForms.add real
    except CatchableError: discard
  for home in homeForms:
    if p == home: return "~"
    if p.startsWith(home & "/") or p.startsWith(home & "\\"): return "~" & p[home.len .. ^1]
  p
