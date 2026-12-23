## Remembers the last catalog scan so a second look within a few minutes is
## instant. One line per scanned root, followed by one line per child row,
## then what each wildcard pattern matched.

import std/[atomics, os, sets, strutils, tables, times]
import ./[paths, scan]

type
  CachedRow* = object
    name*: string
    bytes*, files*, newest*: int64
    denied*, protected*: int

  CachedRoot* = object
    split*: int
    taken*: int64                         ## when this root was scanned
    row*: CachedRow
    children*: seq[CachedRow]

  ScanCache* = object
    roots*: Table[string, CachedRoot]
    globs*: GlobMemo                      ## wildcard patterns and their matches

const
  Magic = "diskfull-scan 2"
  MaxAgeSeconds* = 30 * 60

proc cacheFile*(): string =
  when defined(macosx): getHomeDir() / "Library" / "Caches" / "diskfull" / "scan"
  else: getCacheDir() / "diskfull" / "scan"

proc load*(path = cacheFile(), now = getTime().toUnix): ScanCache =
  ## The stored scan without the roots and wildcard matches that are too old;
  ## empty when the file is missing or unreadable. Each root carries its own
  ## time, because a filtered run scans and stores only some of them.
  var text: string
  try: text = readFile(path)
  except CatchableError: return
  proc current(taken: int64): bool = taken <= now and now - taken <= MaxAgeSeconds
  var root = ""
  var glob = ""
  var first = true
  try:
    for line in text.splitLines:
      if first:
        first = false
        if line != Magic: return ScanCache()
        continue
      let f = line.split('\t')
      if f.len == 9 and f[0] == "R":
        root = ""
        glob = ""
        let taken = parseBiggestInt(f[7])
        if not current(taken): continue
        root = f[8]
        result.roots[root] = CachedRoot(split: parseInt(f[1]), taken: taken, row: CachedRow(
          bytes: parseBiggestInt(f[2]), files: parseBiggestInt(f[3]), denied: parseInt(f[4]),
          protected: parseInt(f[5]), newest: parseBiggestInt(f[6])))
      elif f.len == 6 and f[0] == "C":
        if root.len > 0:
          result.roots[root].children.add CachedRow(
            bytes: parseBiggestInt(f[1]), files: parseBiggestInt(f[2]), denied: parseInt(f[3]),
            protected: parseInt(f[4]), name: f[5])
      elif f.len == 3 and f[0] == "G":
        root = ""
        glob = ""
        let taken = parseBiggestInt(f[1])
        if not current(taken): continue
        glob = f[2]
        result.globs[glob] = (taken, newSeq[string]())
      elif f.len == 2 and f[0] == "P":
        if glob.len > 0: result.globs[glob].paths.add f[1]
  except ValueError:
    return ScanCache()

proc clean(s: string): bool = '\t' notin s and '\n' notin s and '\r' notin s

proc save*(s: ptr Scanner, splits: Table[int, int], path = cacheFile(),
           now = getTime().toUnix, taken = initTable[int, int64](),
           carry = ScanCache(), globs = GlobMemo()) =
  ## Stores every root row of `s` with its child rows. `splits` gives the
  ## split depth each root was scanned with, `taken` the scan time of the
  ## roots that came from the stored scan. Roots of `carry` that this run did
  ## not look at are kept, so a filtered run does not discard the rest.
  var kids: Table[int, seq[int]]
  for i, f in s.found:
    if f.parent >= 0: kids.mgetOrPut(f.parent, @[]).add i
  var text = newStringOfCap(64 * 1024)
  text.add Magic & "\n"
  var written: HashSet[string]
  for i, f in s.found:
    if f.parent >= 0 or f.rule >= 0 or not clean(f.path): continue
    let slot = f.slot
    written.incl f.path
    text.add "R\t" & $splits.getOrDefault(i) & "\t" & $slot.bytes.load & "\t" &
      $slot.files.load & "\t" & $slot.denied.load & "\t" & $slot.protected.load & "\t" &
      $slot.newest.load & "\t" & $taken.getOrDefault(i, now) & "\t" & f.path & "\n"
    for k in kids.getOrDefault(i):
      let c = s.found[k]
      if not clean(c.name): continue
      text.add "C\t" & $c.slot.bytes.load & "\t" & $c.slot.files.load & "\t" &
        $c.slot.denied.load & "\t" & $c.slot.protected.load & "\t" & c.name & "\n"
  for rootPath, r in carry.roots:
    if rootPath in written: continue
    text.add "R\t" & $r.split & "\t" & $r.row.bytes & "\t" & $r.row.files & "\t" &
      $r.row.denied & "\t" & $r.row.protected & "\t" & $r.row.newest & "\t" & $r.taken &
      "\t" & rootPath & "\n"
    for c in r.children:
      text.add "C\t" & $c.bytes & "\t" & $c.files & "\t" & $c.denied & "\t" &
        $c.protected & "\t" & c.name & "\n"
  for pattern, g in globs:
    if not clean(pattern): continue
    text.add "G\t" & $g.taken & "\t" & pattern & "\n"
    for p in g.paths:
      if clean(p): text.add "P\t" & p & "\n"
  for pattern, g in carry.globs:
    if pattern in globs or not clean(pattern): continue
    text.add "G\t" & $g.taken & "\t" & pattern & "\n"
    for p in g.paths:
      if clean(p): text.add "P\t" & p & "\n"
  try:
    createDir(parentDir(path))
    writeFile(path & ".tmp", text)
    moveFile(path & ".tmp", path)
  except CatchableError:
    discard
