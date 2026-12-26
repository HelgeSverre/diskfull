## Turns scan results into the rows that get printed.

import std/[algorithm, atomics, os, sets, strutils, tables, times]
import ./[cache, catalog, paths, render, scan, util]

type
  Filters* = object
    minSize*: int64
    items*: int           ## -1 means all
    safeOnly*: bool
    olderDays*: int
    flat*: bool
    text*: string         ## project scan: part of a path or rule name

  Summary* = object
    bytes*: int64
    safeBytes*: int64
    files*: int64
    rows*: int            ## locations or artifact directories with content
    projects*: int
    hidden*: int          ## rows below the size threshold
    hiddenBytes*: int64
    protected*: int       ## rows unreadable without Full Disk Access
    needRoot*: int

  LocationScan* = object
    tool*, location*: int
    globbed*: bool        ## a wildcard matched: each path is an item of its own
    roots*: seq[int]      ## indexes into the scanner's rows
    paths*: seq[string]

  CatalogPlan* = object
    scans*: seq[LocationScan]
    splits*: Table[int, int]   ## split depth per scanned root row
    fresh*: int                ## roots that had to be scanned
    reused*: int               ## roots answered from the stored scan
    taken*: Table[int, int64]  ## scan time of the reused roots
    oldest*: int64             ## scan time of the oldest reused root

  Totals = object
    bytes, files, newest: int64
    denied, protected: int

proc verdictOf*(s: Safety): Verdict =
  case s
  of sYes: vSafe
  of sCaution: vCheck
  of sNo: vKeep

proc bySize(a, b: Row): int = cmp(b.bytes, a.bytes)

proc ageOf*(mtime, now: int64): string =
  if mtime <= 0: return ""
  let days = max(now - mtime, 0) div 86400
  if days < 1: "today"
  elif days < 14: $days & " d"
  elif days < 60: $(days div 7) & " w"
  elif days < 730: $(days div 30) & " mo"
  else: $(days div 365) & " y"

proc add(t: var Totals, s: ptr Slot) =
  t.bytes += s.bytes.load
  t.files += s.files.load
  t.denied += int(s.denied.load)
  t.protected += int(s.protected.load)
  t.newest = max(t.newest, s.newest.load)

proc accessOf(t: Totals): Access =
  if t.bytes > 0: acOk
  elif t.protected > 0: acProtected
  elif t.denied > 0: acRoot
  else: acOk

proc statTime(path: string): int64 =
  try: getLastModificationTime(path).toUnix
  except CatchableError: 0

# --- catalog scan ------------------------------------------------------------

proc realPath(p: string): string =
  try: expandFilename(p)
  except CatchableError: p

proc plan*(s: ptr Scanner, cat: Catalog, stored: ScanCache,
           wanted: proc (tool: Tool, loc: Location): bool = nil): CatalogPlan =
  ## Resolves every catalog location to the paths that exist here and queues
  ## them. Each path is scanned once: a location nested inside another is
  ## left out of the outer one, and a path named twice goes to the first.
  ## Roots found in `stored` are taken from there instead of being scanned,
  ## unless something was added to or removed from them since.
  ## Locations that `wanted` turns down are not scanned and get no row, but
  ## they still keep their paths out of the locations around them, so the
  ## rows that remain show the same sizes as in a full scan.
  var realCache: Table[string, string]
  proc resolve(p: string): string =
    if p in stored.roots: return p
    if p in realCache: return realCache[p]
    result = realPath(p)
    realCache[p] = result

  # When filtering, expand wanted locations first so unwanted templates whose
  # static prefix cannot overlap any wanted path do not touch the filesystem.
  var wantedExpanded: Table[(int, int), seq[string]]
  var wantedPaths: HashSet[string]
  var wantedParents: HashSet[string]   # every directory above a wanted path

  proc mayOverlap(prefix: string): bool =
    ## Whether something below `prefix` can be a wanted path, or lie in one.
    if prefix in wantedPaths or prefix in wantedParents: return true
    var dir = prefix
    while true:
      let up = parentDir(dir)
      if up.len == 0 or up == dir: return false
      if up in wantedPaths: return true
      dir = up
  if wanted != nil:
    for ti, tool in cat.tools:
      for li, loc in tool.locations:
        if not wanted(tool, loc): continue
        var paths: seq[string]
        for tmpl in loc.paths:
          for p in expandPath(tmpl):
            let real = resolve(p)
            paths.add real
            if not wantedPaths.containsOrIncl(real):
              var dir = real
              while true:
                let up = parentDir(dir)
                if up.len == 0 or up == dir or wantedParents.containsOrIncl(up): break
                dir = up
        if paths.len > 0:
          wantedExpanded[(ti, li)] = move(paths)

  var seen: HashSet[string]
  let home = getHomeDir().strip(leading = false, chars = {DirSep})
  var pending: seq[tuple[scan: int, path: string, split: int]]
  for ti, tool in cat.tools:
    for li, loc in tool.locations:
      let isWanted = wanted == nil or wanted(tool, loc)
      var ls = LocationScan(tool: ti, location: li)
      if wanted != nil and isWanted:
        for tmpl in loc.paths:
          if '*' in tmpl: ls.globbed = true
        for real in wantedExpanded.getOrDefault((ti, li)):
          if real.count(DirSep) < 2 or real in seen or
              (home & DirSep).startsWith(real & DirSep): continue
          seen.incl real
          ls.paths.add real
      elif wanted != nil and not isWanted:
        if wantedPaths.len == 0: continue
        for tmpl in loc.paths:
          var ok: bool
          let pref = staticPrefix(tmpl, ok)
          if not ok: continue
          if not mayOverlap(resolve(pref)): continue
          for p in expandPath(tmpl):
            let real = resolve(p)
            if real.count(DirSep) < 2 or real in seen or
                (home & DirSep).startsWith(real & DirSep): continue
            seen.incl real
            ls.paths.add real
      else:
        for tmpl in loc.paths:
          if '*' in tmpl: ls.globbed = true
          for p in expandPath(tmpl):
            let real = resolve(p)
            if real.count(DirSep) < 2 or real in seen or
                (home & DirSep).startsWith(real & DirSep): continue
            seen.incl real
            ls.paths.add real
      if ls.paths.len == 0: continue
      if not isWanted:
        for p in ls.paths: pending.add (-1, p, 0)
        continue
      result.scans.add ls
      for p in ls.paths:
        pending.add (result.scans.high, p, if loc.each and not ls.globbed: 1 else: 0)
  for item in pending:
    if item.scan < 0:
      if dirExists(item.path): s.claim item.path
      else:
        let (dir, name) = splitPath(item.path)
        s.claimFile(dir, name)
      continue
    let ls = addr result.scans[item.scan]
    if dirExists(item.path):
      let split = item.split
      s.claim item.path
      var root: int
      if item.path in stored.roots and stored.roots[item.path].split == split and
          statTime(item.path) <= stored.roots[item.path].taken:
        let c = stored.roots[item.path]
        root = s.addKnown(item.path, "", -1, c.row.bytes, c.row.files, c.row.newest,
                          c.row.denied, c.row.protected)
        for k in c.children:
          discard s.addKnown(item.path / k.name, k.name, root, k.bytes, k.files, 0,
                             k.denied, k.protected)
        inc result.reused
        result.taken[root] = c.taken
        if result.oldest == 0 or c.taken < result.oldest: result.oldest = c.taken
      else:
        root = s.addRoot(item.path, split)
        inc result.fresh
      result.splits[root] = split
      ls.roots.add root
    else:
      let (dir, name) = splitPath(item.path)
      s.claimFile(dir, name)
      if item.path in stored.roots:
        # Files come from the stored scan too, or a log that grows between
        # two runs would make their totals differ.
        let c = stored.roots[item.path]
        let root = s.addKnown(item.path, "", -1, c.row.bytes, c.row.files, c.row.newest,
                              c.row.denied, c.row.protected)
        result.taken[root] = c.taken
        ls.roots.add root
      else:
        ls.roots.add s.addFile(item.path)

proc itemRows(items: var seq[Row], total: int64, f: Filters, dropLone = true): seq[Row] =
  ## The largest child rows, with the rest folded into one line.
  items.sort(bySize)
  var shown = 0'i64
  for r in items:
    if r.bytes < f.minSize or r.bytes == 0: break
    if f.items >= 0 and result.len >= f.items: break
    shown += r.bytes
    result.add r
  # One child holding nearly everything says nothing the parent row does not.
  if dropLone and result.len == 1 and result[0].bytes * 100 >= total * 95: return @[]
  let rest = items.len - result.len
  if result.len > 0 and rest > 0 and total > shown:
    result.add Row(label: $rest & " more", bytes: total - shown, faint: true)

proc catalogRows*(s: ptr Scanner, cat: Catalog, plan: CatalogPlan, f: Filters,
                  categories: seq[string], sum: var Summary): seq[Row] =
  ## Category rows, each holding tool rows, each holding location rows.
  var kids: Table[int, seq[int]]
  for i, found in s.found:
    if found.parent >= 0: kids.mgetOrPut(found.parent, @[]).add i

  var toolRows: Table[int, seq[Row]]
  for ls in plan.scans:
    let tool = cat.tools[ls.tool]
    if categories.len > 0 and tool.cat notin categories: continue
    let loc = tool.locations[ls.location]
    var total: Totals
    var items: seq[Row]
    for ri in ls.roots:
      var own: Totals
      own.add s.found[ri].slot
      for ki in kids.getOrDefault(ri):
        var kt: Totals
        kt.add s.found[ki].slot
        own.bytes += kt.bytes
        own.files += kt.files
        own.denied += kt.denied
        own.protected += kt.protected
        if loc.each and not ls.globbed:
          items.add Row(label: s.found[ki].name, bytes: kt.bytes, files: kt.files,
                        paths: @[tildePath(s.found[ri].path / s.found[ki].name)])
      if loc.each and ls.globbed:
        items.add Row(label: extractFilename(s.found[ri].path), bytes: own.bytes,
                      files: own.files, path: tildePath(s.found[ri].path))
      total.bytes += own.bytes
      total.files += own.files
      total.denied += own.denied
      total.protected += own.protected
    let access = accessOf(total)
    if access == acProtected: inc sum.protected
    elif access == acRoot: inc sum.needRoot
    if total.bytes == 0 and access == acOk: continue
    if f.safeOnly and loc.safe != sYes: continue
    sum.bytes += total.bytes
    sum.files += total.files
    if total.bytes > 0: inc sum.rows
    if loc.safe == sYes: sum.safeBytes += total.bytes
    if total.bytes < f.minSize and not (access != acOk and f.minSize == 0):
      if total.bytes > 0:
        inc sum.hidden
        sum.hiddenBytes += total.bytes
      continue
    var row = Row(label: loc.title, detail: loc.detail, bytes: total.bytes,
                  files: total.files, verdict: verdictOf(loc.safe), access: access,
                  note: loc.note, clean: loc.clean)
    for p in ls.paths: row.paths.add tildePath(p)
    row.children = itemRows(items, total.bytes, f)
    # Items that share a name are told apart by their paths.
    var names: HashSet[string]
    var clash = false
    for it in row.children:
      if names.containsOrIncl(it.label): clash = true
    if clash:
      for it in row.children:
        if it.path.len > 0:
          it.label = it.path
          it.path = ""
        elif it.paths.len > 0:
          it.path = it.paths[0]
    var withPaths = false
    for c in row.children:
      if c.path.len > 0: withPaths = true
    if not withPaths:
      row.path = row.paths[0]
      if ls.paths.len > 1: row.path.add " +" & $(ls.paths.len - 1)
    toolRows.mgetOrPut(ls.tool, @[]).add row

  if f.flat:
    for ti, rows in toolRows:
      for r in rows:
        r.label = cat.tools[ti].name & " · " & r.label
        r.detail = ""
        r.children = @[]
        result.add r
    result.sort(bySize)
    return

  var byCategory: Table[string, seq[Row]]
  for ti, rows in toolRows:
    let tool = cat.tools[ti]
    var row: Row
    if rows.len == 1:
      row = rows[0]
      row.detail = row.label
      row.label = tool.name
      if row.note.len == 0: row.note = tool.about
    else:
      var sorted = rows
      sorted.sort(bySize)
      row = Row(label: tool.name, children: sorted, note: tool.about)
      for r in sorted:
        row.bytes += r.bytes
        row.files += r.files
    row.group = true
    byCategory.mgetOrPut(tool.cat, @[]).add row
  for c in Categories:
    if c.id notin byCategory: continue
    var rows = byCategory[c.id]
    rows.sort(bySize)
    var row = Row(label: c.label, icon: c.icon, group: true, children: rows)
    for r in rows:
      row.bytes += r.bytes
      row.files += r.files
    result.add row
  result.sort(bySize)

# --- project scan ------------------------------------------------------------

proc lastWorkedOn(project, stopAt: string, cache: var Table[string, int64]): int64 =
  ## When the repository that holds `project` last saw a commit, checkout,
  ## stage or fetch; 0 outside a repository.
  var dir = project
  var visited: seq[string]
  while true:
    if dir in cache:
      result = cache[dir]
      break
    visited.add dir
    let git = dir / ".git"
    if dirExists(git):
      for f in ["HEAD", "index", "logs/HEAD", "FETCH_HEAD"]:
        result = max(result, statTime(git / f))
      break
    elif fileExists(git):
      result = statTime(git)
      break
    let up = parentDir(dir)
    if up.len == 0 or up == dir or dir == stopAt: break
    dir = up
  for v in visited: cache[v] = result

proc stopFor(project: string, roots: seq[string]): string =
  for r in roots:
    if project == r or project.startsWith(r & DirSep): result = r

proc matches(found: Found, rule: ProjectRule, roots: seq[string], text: string): bool =
  ## Whether `text` occurs in the rule's name or in the path below the
  ## searched directory, without regard to case.
  if text.len == 0: return true
  let t = text.toLowerAscii
  let below = found.path[min(stopFor(found.project, roots).len, found.path.len) .. ^1]
  t in below.toLowerAscii or t in rule.name.toLowerAscii

proc wantedArtifacts*(s: ptr Scanner, cat: Catalog, roots: seq[string], f: Filters): seq[int] =
  ## The artifact directories the filters can show, decided from what the
  ## search found, before anything is sized. `--older`, `--safe` and
  ## `--filter` then read only those.
  let now = getTime().toUnix
  var gitTimes: Table[string, int64]
  var ages: Table[string, int64]
  for found in s.found:
    if found.rule < 0: continue
    if found.project notin ages:
      ages[found.project] = lastWorkedOn(found.project, stopFor(found.project, roots), gitTimes)
    # Outside a repository the age comes from the first artifact that has one.
    if ages[found.project] == 0: ages[found.project] = found.projectMtime
  for i, found in s.found:
    if found.rule < 0: continue
    let mtime = ages[found.project]
    if f.olderDays > 0 and (mtime == 0 or now - mtime < int64(f.olderDays) * 86400): continue
    if f.safeOnly and cat.rules[found.rule].safe != sYes: continue
    if not found.matches(cat.rules[found.rule], roots, f.text): continue
    result.add i

proc projectRows*(s: ptr Scanner, cat: Catalog, roots: seq[string], f: Filters,
                  sum: var Summary): seq[Row] =
  ## One row per project, holding a row per artifact directory.
  let now = getTime().toUnix
  var order: seq[string]
  var byProject: Table[string, seq[int]]
  for i, found in s.found:
    if found.rule < 0: continue
    if found.project notin byProject: order.add found.project
    byProject.mgetOrPut(found.project, @[]).add i
  var gitTimes: Table[string, int64]

  proc display(path: string): string =
    if roots.len == 1 and path.startsWith(roots[0] & DirSep): path[roots[0].len + 1 .. ^1]
    elif roots.len == 1 and path == roots[0]: "."
    else: tildePath(path)

  for project in order:
    var mtime = lastWorkedOn(project, stopFor(project, roots), gitTimes)
    var artifacts: seq[Row]
    var total: Totals
    var safeBytes = 0'i64
    for i in byProject[project]:
      let found = s.found[i]
      let rule = cat.rules[found.rule]
      var t: Totals
      t.add found.slot
      if mtime == 0: mtime = found.projectMtime
      if f.safeOnly and rule.safe != sYes: continue
      if not found.matches(rule, roots, f.text): continue
      if t.bytes == 0: continue
      var label = found.path
      if label.startsWith(project & DirSep): label = label[project.len + 1 .. ^1]
      else: label = extractFilename(label)
      var note = rule.note
      if rule.regen.len > 0: note = "Regenerate: " & rule.regen
      artifacts.add Row(label: label, detail: rule.name, bytes: t.bytes, files: t.files,
                        verdict: verdictOf(rule.safe), note: note,
                        path: tildePath(found.path))
      total.bytes += t.bytes
      total.files += t.files
      if rule.safe == sYes: safeBytes += t.bytes
    if artifacts.len == 0: continue
    if f.olderDays > 0 and (mtime == 0 or now - mtime < int64(f.olderDays) * 86400): continue
    sum.bytes += total.bytes
    sum.files += total.files
    sum.safeBytes += safeBytes
    sum.rows += artifacts.len
    inc sum.projects
    let age = ageOf(mtime, now)
    if f.flat:
      for a in artifacts:
        if a.bytes < f.minSize:
          inc sum.hidden
          sum.hiddenBytes += a.bytes
          continue
        a.label = display(project) & DirSep & a.label
        a.age = age
        a.path = ""
        result.add a
      continue
    if total.bytes < f.minSize:
      inc sum.hidden
      sum.hiddenBytes += total.bytes
      continue
    var row: Row
    if artifacts.len == 1:
      row = artifacts[0]
      row.detail = row.label
      row.path = ""
    else:
      row = Row(bytes: total.bytes, files: total.files)
      row.children = itemRows(artifacts, total.bytes, f, dropLone = false)
      for c in row.children: c.path = ""
    row.label = display(project)
    row.group = true
    row.age = age
    result.add row
  result.sort(bySize)

proc formatCount*(n: int64): string =
  if n >= 1_000_000: formatFloat(float(n) / 1e6, ffDecimal, 1) & "M"
  elif n >= 10_000: $(n div 1000) & "k"
  else: $n

proc humanBytes*(n: int64): string = humanSize(n)
