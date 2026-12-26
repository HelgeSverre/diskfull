import std/[algorithm, atomics, os, osproc, strutils, tables, tempfiles, times, unittest]
import diskfull/[cache, catalog, paths, render, report, scan]

proc fill(path: string, bytes: int) =
  createDir(parentDir(path))
  writeFile(path, repeat('x', bytes))

when defined(posix): import std/posix

proc duBytes(path: string): int64 =
  when defined(windows):
    # No allocated sizes on Windows: the scanner reports file lengths.
    for f in walkDirRec(path): result += getFileSize(f)
  else:
    result = parseBiggestInt(execProcess("du", args = ["-sk", path], options = {poUsePath}).split('\t')[0]) * 1024

proc ownBytes(dir: string): int64 =
  ## Blocks of the directory itself, which `du` counts and which belong to
  ## no row when the directory is only the parent of the scanned ones.
  when defined(posix):
    var st: Stat
    if stat(dir.cstring, st) == 0: result = int64(st.st_blocks) * 512

proc find(rows: seq[Row], label: string): Row =
  for r in rows:
    if r.label == label: return r
    let hit = find(r.children, label)
    if hit != nil: return hit

suite "catalog report":
  setup:
    let root = createTempDir("diskfull-report-", "")
    let real = expandFilename(root)
    fill(real / "caches" / "known" / "blob", 400_000)
    fill(real / "caches" / "unknown-app" / "blob", 250_000)
    fill(real / "caches" / "tiny" / "blob", 1000)
    fill(real / "versions" / "v1" / "bin", 300_000)
    fill(real / "versions" / "v2" / "bin", 100_000)
    fill(real / "disk.img", 500_000)
    var cat: Catalog
    parseCatalog("""
[known] Known Tool
cat = lang
  @ Cache
  safe = yes
  clean = known clean
  mac = $1/caches/known
  @ Versions
  safe = caution
  each = true
  mac = $1/versions
  @ Missing
  mac = $1/not-there

[image] Image Tool
cat = vm
  @ Disk image
  safe = no
  mac = $1/disk.img

[generic] Caches
cat = system
  @ Other caches
  safe = yes
  each = true
  mac = $1/caches
""".replace("$1", real), cat, "mac")
  teardown:
    removeDir(root)

  test "nested locations are counted once and catch-all rows hold the rest":
    let s = newScanner()
    let p = s.plan(cat, ScanCache())
    s.start(2)
    s.finish()
    var sum: Summary
    let rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1), @[], sum)
    check sum.bytes == duBytes(real) - ownBytes(real)
    check sum.rows == 4
    check find(rows, "Cache").bytes == duBytes(real / "caches" / "known")
    let other = find(rows, "Caches")
    check other.detail == "Other caches"
    check other.bytes == duBytes(real / "caches") - duBytes(real / "caches" / "known")
    check other.children[0].label == "unknown-app"
    check find(rows, "known") == nil
    let versions = find(rows, "Versions")
    check versions.children.len == 2
    check versions.children[0].label == "v1"
    check versions.verdict == vCheck
    check find(rows, "Image Tool").verdict == vKeep
    check find(rows, "Missing") == nil
    check sum.safeBytes == find(rows, "Cache").bytes + other.bytes

  test "filters: size threshold, item limit, safe only, category, flat":
    let s = newScanner()
    let p = s.plan(cat, ScanCache())
    s.start(2)
    s.finish()
    var sum: Summary
    var rows = catalogRows(s, cat, p, Filters(minSize: 280_000, items: 1), @[], sum)
    check sum.hidden == 1
    check find(rows, "Caches") == nil
    check find(rows, "Versions").children.len == 2
    check find(rows, "Versions").children[1].label == "1 more"
    sum = Summary()
    rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1, safeOnly: true), @[], sum)
    check find(rows, "Versions") == nil and find(rows, "Image Tool") == nil
    check sum.bytes == sum.safeBytes
    sum = Summary()
    rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1), @["vm"], sum)
    check rows.len == 1 and rows[0].label == "Virtual machines"
    sum = Summary()
    rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1, flat: true), @[], sum)
    check rows.len == 4
    check rows[0].label == "Image Tool · Disk image"
    for i in 1 ..< rows.len: check rows[i - 1].bytes >= rows[i].bytes

  test "a stored scan gives the same rows without scanning":
    let file = real / "scan-cache"
    let s = newScanner()
    let p = s.plan(cat, ScanCache())
    s.start(2)
    s.finish()
    cache.save(s, p.splits, file)
    var sum: Summary
    let first = catalogRows(s, cat, p, Filters(minSize: 0, items: -1), @[], sum)

    let stored = cache.load(file)
    check stored.roots.len == 4   # three directories and the image file
    let s2 = newScanner()
    let p2 = s2.plan(cat, stored)
    check p2.fresh == 0 and p2.reused == 3
    s2.start(2)
    s2.finish()
    var sum2: Summary
    let second = catalogRows(s2, cat, p2, Filters(minSize: 0, items: -1), @[], sum2)
    check sum2.bytes == sum.bytes
    check find(second, "Versions").children.len == 2
    check find(second, "Caches").children[0].label == find(first, "Caches").children[0].label

    check cache.load(file, now = getTime().toUnix + MaxAgeSeconds + 5).roots.len == 0
    writeFile(file, "garbage\n")
    check cache.load(file).roots.len == 0

  test "a filtered run scans only what it shows and keeps the same sizes":
    let file = real / "scan-cache"
    let s = newScanner()
    let safeOnly = proc (tool: Tool, loc: Location): bool = loc.safe == sYes
    let p = s.plan(cat, ScanCache(), safeOnly)
    check p.scans.len == 2          # Cache and Other caches; Versions and the image are left out
    check p.fresh == 2
    s.start(2)
    s.finish()
    var sum: Summary
    let rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1, safeOnly: true), @[], sum)
    check find(rows, "Versions") == nil
    check find(rows, "Known Tool").bytes == duBytes(real / "caches" / "known")
    check find(rows, "Caches").bytes ==
      duBytes(real / "caches") - duBytes(real / "caches" / "known")
    cache.save(s, p.splits, file, now = 1000)
    # The folders last changed before that made-up scan time.
    for dir in [real / "caches", real / "caches" / "known"]:
      setLastModificationTime(dir, fromUnix(500))

    # A full run afterwards reuses those two and scans the rest; saving it
    # keeps each root's own time, and the older ones expire first.
    let stored = cache.load(file, now = 1010)
    check stored.roots.len == 2
    let s2 = newScanner()
    let p2 = s2.plan(cat, stored)
    check p2.reused == 2 and p2.fresh == 1
    check p2.oldest == 1000
    s2.start(2)
    s2.finish()
    cache.save(s2, p2.splits, file, now = 1500, taken = p2.taken, carry = stored)
    check cache.load(file, now = 1600).roots.len == 4
    check cache.load(file, now = 1000 + MaxAgeSeconds + 5).roots.len == 2
    check cache.load(file, now = 1500 + MaxAgeSeconds + 5).roots.len == 0

  test "a location that is filtered out still keeps its folder out of the one around it":
    let s = newScanner()
    let onlyCatchAll = proc (tool: Tool, loc: Location): bool = tool.id == "generic"
    let p = s.plan(cat, ScanCache(), onlyCatchAll)
    check p.scans.len == 1
    s.start(2)
    s.finish()
    var sum: Summary
    let rows = catalogRows(s, cat, p, Filters(minSize: 0, items: -1), @[], sum)
    check find(rows, "Caches").bytes ==
      duBytes(real / "caches") - duBytes(real / "caches" / "known")

  test "wildcard matches are stored with the scan":
    let file = real / "scan-cache"
    var globs: GlobMemo
    globs[real & "/versions/*"] = (2000'i64, @[real / "versions" / "v1"])
    let s = newScanner()
    cache.save(s, initTable[int, int](), file, now = 2000, globs = globs)
    check cache.load(file, now = 2100).globs[real & "/versions/*"].paths ==
      @[real / "versions" / "v1"]
    check cache.load(file, now = 2000 + MaxAgeSeconds + 5).globs.len == 0

  test "a stored folder is scanned again once its entries change":
    let file = real / "scan-cache"
    let s = newScanner()
    let p = s.plan(cat, ScanCache())
    s.start(2)
    s.finish()
    cache.save(s, p.splits, file)
    removeDir(real / "versions" / "v2")
    setLastModificationTime(real / "versions", getTime() + initDuration(seconds = 5))
    let s2 = newScanner()
    let p2 = s2.plan(cat, cache.load(file))
    check p2.fresh == 1 and p2.reused == 2
    s2.start(2)
    s2.finish()
    var sum: Summary
    let rows = catalogRows(s2, cat, p2, Filters(minSize: 0, items: -1), @[], sum)
    check find(rows, "v2") == nil
    check find(rows, "Versions").bytes == duBytes(real / "versions")

  test "stored wildcard matches that were deleted are left out":
    let pattern = real / "versions" / "*"
    globMemo[pattern] = (getTime().toUnix, @[real / "versions" / "v1", real / "versions" / "gone"])
    check expandPath(pattern) == @[real / "versions" / "v1"]
    globMemo.del pattern

  test "children that share a name show their paths":
    fill(real / "other" / "v1" / "bin", 200_000)
    fill(real / "other" / "v3" / "bin", 150_000)
    var two: Catalog
    parseCatalog("""
[tool] Tool
cat = lang
  @ Builds
  each = true
  mac = $1/versions
  mac = $1/other
""".replace("$1", real), two, "mac")
    let s = newScanner()
    let p = s.plan(two, ScanCache())
    s.start(2)
    s.finish()
    var sum: Summary
    let builds = catalogRows(s, two, p, Filters(minSize: 0, items: -1), @[], sum)[0].children[0]
    check builds.children.len == 4
    check builds.path == ""
    for c in builds.children:
      check c.path == c.paths[0]
      check c.path.endsWith(DirSep & c.label)
    check builds.children[0].path != builds.children[1].path

    # Without a clash the location keeps its path and the rows only store theirs.
    sum = Summary()
    let s2 = newScanner()
    let p2 = s2.plan(cat, ScanCache())
    s2.start(2)
    s2.finish()
    let versions = find(catalogRows(s2, cat, p2, Filters(minSize: 0, items: -1), @[], sum), "Versions")
    check versions.path == tildePath(real / "versions")
    check versions.children[0].path == ""
    check versions.children[0].paths == @[tildePath(real / "versions" / "v1")]

suite "project report":
  test "projects group their artifacts and --older filters by age":
    let root = createTempDir("diskfull-projects-", "")
    defer: removeDir(root)
    let real = expandFilename(root)
    fill(real / "new" / "Cargo.toml", 10)
    fill(real / "new" / "target" / "debug" / "bin", 300_000)
    fill(real / "old" / "package.json", 10)
    fill(real / "old" / "node_modules" / "x" / "index.js", 200_000)
    fill(real / "old" / ".next" / "cache" / "blob", 100_000)
    createDir(real / "old" / ".git")
    writeFile(real / "old" / ".git" / "HEAD", "ref")
    setLastModificationTime(real / "old" / ".git" / "HEAD", getTime() - initDuration(days = 400))
    var cat: Catalog
    parseCatalog("""
[project:node] Node dependencies
dir = node_modules
safe = yes
regen = npm ci
[project:next] Next.js build output
dir = .next
marker = package.json
safe = caution
[project:cargo] Cargo target dir
dir = target
marker = Cargo.toml
safe = yes
""", cat, "mac")
    var rules: RuleSet
    for r in cat.rules: rules.addRule(r.dirs, r.markers, r.inside)
    rules.addSkip(".git")
    let s = newScanner()
    s.setRules(rules)
    s.addSearch(real)
    s.start(2)
    s.finish()
    var sum: Summary
    var rows = projectRows(s, cat, @[real], Filters(minSize: 0, items: -1), sum)
    check sum.projects == 2 and sum.rows == 3
    check rows.len == 2
    let old = find(rows, "old")
    check old.children.len == 2
    check old.children[0].label == "node_modules"
    check old.children[0].note == "Regenerate: npm ci"
    check old.age == "13 mo"
    let fresh = find(rows, "new")
    check fresh.detail == "target" and fresh.verdict == vSafe and fresh.age == "today"
    check sum.bytes == duBytes(real / "new" / "target") + duBytes(real / "old" / "node_modules") +
      duBytes(real / "old" / ".next")
    sum = Summary()
    rows = projectRows(s, cat, @[real], Filters(minSize: 0, items: -1, olderDays: 180), sum)
    check rows.len == 1 and rows[0].label == "old"
    sum = Summary()
    rows = projectRows(s, cat, @[real], Filters(minSize: 0, items: -1, safeOnly: true), sum)
    check find(rows, "old").detail == "node_modules"

    # The same filters decide what to size when the search runs first.
    let finder = newScanner()
    var rules2: RuleSet
    for r in cat.rules: rules2.addRule(r.dirs, r.markers, r.inside)
    rules2.addSkip(".git")
    finder.setRules(rules2)
    finder.findOnly = true
    finder.addSearch(real)
    finder.start(2)
    finder.finish()
    check finder.totalBytes.load == 0
    proc names(wanted: seq[int]): seq[string] =
      for i in wanted: result.add finder.found[i].path.relativePath(real).replace('\\', '/')
      result.sort()
    check names(wantedArtifacts(finder, cat, @[real], Filters())) ==
      @["new/target", "old/.next", "old/node_modules"]
    check names(wantedArtifacts(finder, cat, @[real], Filters(olderDays: 180))) ==
      @["old/.next", "old/node_modules"]
    check names(wantedArtifacts(finder, cat, @[real], Filters(olderDays: 180, safeOnly: true))) ==
      @["old/node_modules"]
    check names(wantedArtifacts(finder, cat, @[real], Filters(text: "OLD"))) ==
      @["old/.next", "old/node_modules"]
    check names(wantedArtifacts(finder, cat, @[real], Filters(text: "cargo"))) == @["new/target"]
    # The searched directory's own path does not count as a match.
    check names(wantedArtifacts(finder, cat, @[real], Filters(text: "diskfull-projects"))).len == 0
    sum = Summary()
    rows = projectRows(s, cat, @[real], Filters(minSize: 0, items: -1, text: "next"), sum)
    check rows.len == 1 and rows[0].detail == ".next" and sum.rows == 1
