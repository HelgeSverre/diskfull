## Remembers the last catalog scan so a second look within a few minutes is
## instant. One line per scanned root, followed by one line per child row.

import std/[atomics, os, strutils, tables, times]
import ./scan

type
  CachedRow* = object
    name*: string
    bytes*, files*, newest*: int64
    denied*, protected*: int

  CachedRoot* = object
    split*: int
    row*: CachedRow
    children*: seq[CachedRow]

  ScanCache* = object
    taken*: int64                         ## when the scan ran, Unix seconds
    roots*: Table[string, CachedRoot]

const
  Magic = "diskfull-scan 1"
  MaxAgeSeconds* = 30 * 60

proc cacheFile*(): string =
  when defined(macosx): getHomeDir() / "Library" / "Caches" / "diskfull" / "scan"
  else: getCacheDir() / "diskfull" / "scan"

proc load*(path = cacheFile(), now = getTime().toUnix): ScanCache =
  ## The stored scan, or an empty one when missing, unreadable or too old.
  var text: string
  try: text = readFile(path)
  except CatchableError: return
  var current = ""
  var first = true
  try:
    for line in text.splitLines:
      if first:
        first = false
        let head = line.split('\t')
        if head.len != 2 or head[0] != Magic: return ScanCache()
        result.taken = parseBiggestInt(head[1])
        if now - result.taken > MaxAgeSeconds or result.taken > now: return ScanCache()
        continue
      let f = line.split('\t')
      if f.len == 8 and f[0] == "R":
        current = f[7]
        result.roots[current] = CachedRoot(split: parseInt(f[1]), row: CachedRow(
          bytes: parseBiggestInt(f[2]), files: parseBiggestInt(f[3]), denied: parseInt(f[4]),
          protected: parseInt(f[5]), newest: parseBiggestInt(f[6])))
      elif f.len == 6 and f[0] == "C" and current.len > 0:
        result.roots[current].children.add CachedRow(
          bytes: parseBiggestInt(f[1]), files: parseBiggestInt(f[2]), denied: parseInt(f[3]),
          protected: parseInt(f[4]), name: f[5])
  except ValueError:
    return ScanCache()

proc clean(s: string): bool = '\t' notin s and '\n' notin s and '\r' notin s

proc save*(s: ptr Scanner, splits: Table[int, int], path = cacheFile(),
           now = getTime().toUnix) =
  ## Stores every root row of `s` with its child rows. `splits` gives the
  ## split depth each root was scanned with.
  var kids: Table[int, seq[int]]
  for i, f in s.found:
    if f.parent >= 0: kids.mgetOrPut(f.parent, @[]).add i
  var text = Magic & "\t" & $now & "\n"
  for i, f in s.found:
    if f.parent >= 0 or f.rule >= 0 or not clean(f.path): continue
    let slot = f.slot
    text.add "R\t" & $splits.getOrDefault(i) & "\t" & $slot.bytes.load & "\t" &
      $slot.files.load & "\t" & $slot.denied.load & "\t" & $slot.protected.load & "\t" &
      $slot.newest.load & "\t" & f.path & "\n"
    for k in kids.getOrDefault(i):
      let c = s.found[k]
      if not clean(c.name): continue
      text.add "C\t" & $c.slot.bytes.load & "\t" & $c.slot.files.load & "\t" &
        $c.slot.denied.load & "\t" & $c.slot.protected.load & "\t" & c.name & "\n"
  try:
    createDir(parentDir(path))
    writeFile(path & ".tmp", text)
    moveFile(path & ".tmp", path)
  except CatchableError:
    discard
