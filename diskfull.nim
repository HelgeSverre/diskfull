import std/[atomics, json, monotimes, os, strutils, tables, terminal, times]
import diskfull/[cache, catalog, completions, interrupt, options, paths, render, report,
                 scan, util, volume]

const
  VersionStr = "diskfull " & staticRead("VERSION").strip()
  CatalogText = [
    staticRead("catalog/system.cat"),
    staticRead("catalog/languages.cat"),
    staticRead("catalog/infra.cat"),
    staticRead("catalog/apps.cat"),
    staticRead("catalog/legacy.cat"),
    staticRead("catalog/projects.cat"),
  ]
  SkipText = staticRead("catalog/skip.txt")

proc fail(msg: string) =
  stderr.writeLine("diskfull: " & msg)
  quit(1)

when defined(macosx):
  proc setiopolicy_np(iotype, scope, policy: cint): cint {.importc, header: "<sys/resource.h>".}

  proc refuseDownloads() =
    ## Cloud-only files and folders (iCloud Drive, File Provider) stay in the
    ## cloud: opening one fails instead of fetching it.
    const
      IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES = 3
      IOPOL_SCOPE_PROCESS = 0
      IOPOL_MATERIALIZE_DATALESS_FILES_OFF = 1
    discard setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                           IOPOL_MATERIALIZE_DATALESS_FILES_OFF)

proc loadCatalog(): Catalog =
  for text in CatalogText: parseCatalog(text, result)
  parseSkipList(SkipText, result)
  # Personal additions: ~/.config/diskfull/*.cat
  let dir = getConfigDir() / "diskfull"
  if dirExists(dir):
    for file in walkFiles(dir / "*.cat"):
      try: parseCatalog(readFile(file), result)
      except CatchableError: discard
  mergeDuplicates(result)

proc plural(n: int, one, many: string): string =
  $n & " " & (if n == 1: one else: many)

proc categoryList(): string =
  var ids: seq[string]
  for c in Categories: ids.add c.id
  ids.join(", ")

proc runScan(s: ptr Scanner, threads: int, quiet: bool): float =
  ## Runs the queued work and returns the seconds it took. On a terminal a
  ## running total is shown on stderr while it works.
  let started = getMonoTime()
  s.start(threads)
  let live = not quiet and isatty(stderr)
  if live:
    while not s.finished():
      sleep(80)
      stderr.write "\r\e[K\e[2m" & humanSize(s.totalBytes.load) & " · " &
        formatCount(s.totalFiles.load) & " files\e[0m"
      stderr.flushFile()
    stderr.write "\r\e[K"
    stderr.flushFile()
  s.finish()
  float((getMonoTime() - started).inMilliseconds) / 1000.0

proc renderOptions(cli: CliOptions): RenderOptions =
  let tty = isatty(stdout)
  let width = if tty: terminalWidth() else: 0
  RenderOptions(color: colorEnabled(cli.colorMode, tty), theme: cli.theme,
                icons: cli.icons, info: cli.info, depth: cli.depth,
                termWidth: if width > 0: width else: 100000)

proc toJson(r: Row): JsonNode =
  result = %*{"name": r.label, "bytes": r.bytes, "files": r.files}
  if r.detail.len > 0: result["detail"] = %r.detail
  if r.verdict != vNone: result["verdict"] = %verdictWord(r.verdict)
  if r.access != acOk: result["access"] = %accessWord(r.access)
  if r.age.len > 0: result["age"] = %r.age
  if r.paths.len > 0: result["paths"] = %r.paths
  elif r.path.len > 0: result["paths"] = %[r.path]
  if r.note.len > 0: result["note"] = %r.note
  if r.clean.len > 0: result["clean"] = %r.clean
  if r.children.len > 0:
    var kids = newJArray()
    for c in r.children:
      if not c.faint: kids.add toJson(c)
    result["children"] = kids

proc writeJson(rows: seq[Row], sum: Summary, seconds: float) =
  var arr = newJArray()
  for r in rows: arr.add toJson(r)
  let doc = %*{"bytes": sum.bytes, "safeBytes": sum.safeBytes, "files": sum.files,
               "seconds": seconds, "rows": arr}
  stdout.write doc.pretty & "\n"

proc notes(sum: Summary, cli: CliOptions): seq[string] =
  if cli.filter.len > 0 and sum.rows == 0 and sum.protected == 0 and sum.needRoot == 0:
    result.add "nothing found here matches \"" & cli.filter & "\""
  if sum.hidden > 0:
    result.add $sum.hidden & " smaller than " & humanSize(cli.minSize) & " not shown (" &
      humanSize(sum.hiddenBytes) & "); -a shows them"
  if sum.protected > 0:
    result.add $sum.protected & " unreadable until the terminal has Full Disk Access"
  if sum.needRoot > 0:
    result.add $sum.needRoot & " readable only by root"

proc printList(cat: Catalog, cli: CliOptions) =
  ## --list: what the catalog knows, without touching the disk.
  var root = Row(label: "catalog", icon: "\u{F02D}")
  var locations = 0
  for c in Categories:
    if cli.categories.len > 0 and c.id notin cli.categories: continue
    var crow = Row(label: c.label, icon: c.icon, group: true)
    for tool in cat.tools:
      if tool.cat != c.id: continue
      var trow = Row(label: tool.name, group: true, note: tool.about)
      for loc in tool.locations:
        if loc.paths.len == 0: continue
        if cli.safeOnly and loc.safe != sYes: continue
        if cli.filter.len > 0 and not matches(tool, loc, cli.filter): continue
        inc locations
        trow.children.add Row(label: loc.title, detail: loc.detail, path: loc.paths[0],
                              paths: loc.paths, verdict: verdictOf(loc.safe),
                              note: loc.note, clean: loc.clean)
      if trow.children.len > 0: crow.children.add trow
    if crow.children.len > 0: root.children.add crow
  var opts = renderOptions(cli)
  let text = renderTree(root, opts)
  # A listing has no sizes: drop the size column.
  for line in text.splitLines:
    if line.len > 0: stdout.write line.replace("      0 B", "         ") & "\n"
  stdout.write $locations & " locations · " & $cat.rules.len & " project rules\n"

proc footer(parts: seq[string], extra: seq[string], color: bool) =
  stdout.write parts.join(" · ") & "\n"
  for e in extra:
    stdout.write (if color: "\e[2m" & e & "\e[0m" else: e) & "\n"

proc diskRow(): Row =
  let home = getHomeDir()
  let v = volumeInfo(home)
  result = Row(label: (when defined(windows): home[0 .. 1] else: "/"), icon: "\u{F0A0}")
  if v.ok:
    result.detail = humanSize(v.total) & " · " & humanSize(v.free) & " free"
    if v.purgeable > 50 * 1024 * 1024:
      result.detail.add " · " & humanSize(v.purgeable) & " purgeable"

template timed(label: string, body: untyped) =
  when defined(diskfullTiming):
    let t0 = getMonoTime()
    body
    stderr.writeLine label & ": " & $((getMonoTime() - t0).inMilliseconds) & " ms"
  else:
    body

proc runCatalog(cli: CliOptions, cat: Catalog) =
  let s = newScanner()
  # --refresh scans everything it shows again, but what a filtered run does
  # not look at stays in the stored scan.
  let kept = cache.load()
  let stored = if cli.refresh: ScanCache() else: kept
  globMemo = stored.globs
  # Only what the filters can show is scanned.
  let safeOnly = cli.safeOnly
  let categories = cli.categories
  let text = cli.filter
  let wanted =
    if safeOnly or categories.len > 0 or text.len > 0:
      proc (tool: Tool, loc: Location): bool =
        (not safeOnly or loc.safe == sYes) and (categories.len == 0 or tool.cat in categories) and
          (text.len == 0 or matches(tool, loc, text))
    else:
      nil
  var scanPlan: CatalogPlan
  timed "plan": scanPlan = s.plan(cat, stored, wanted)
  var seconds: float
  timed "scan": seconds = runScan(s, cli.threads, cli.json)
  if scanPlan.fresh > 0 or stored.roots.len == 0:
    cache.save(s, scanPlan.splits, taken = scanPlan.taken, carry = kept, globs = globMemo)
  var sum: Summary
  let filters = Filters(minSize: cli.minSize, items: cli.items, safeOnly: cli.safeOnly,
                        flat: cli.flat)
  let rows = catalogRows(s, cat, scanPlan, filters, cli.categories, sum)
  if cli.json:
    writeJson(rows, sum, seconds)
    return
  var root: Row
  timed "volume": root = diskRow()
  root.children = rows
  let opts = renderOptions(cli)
  stdout.write renderTree(root, opts)
  var parts = @[humanSize(sum.bytes) & " in " & plural(sum.rows, "location", "locations")]
  if not cli.safeOnly: parts.add humanSize(sum.safeBytes) & " safe to delete"
  parts.add formatCount(sum.files) & (if sum.files == 1: " file" else: " files")
  var extra = notes(sum, cli)
  if scanPlan.reused > 0:
    let minutes = max(getTime().toUnix - scanPlan.oldest, 0) div 60
    parts.add (if scanPlan.fresh > 0: "partly scanned " else: "scanned ") & (if minutes < 1: "just now" else: $minutes & " min ago") &
      " (-r scans again)"
  else:
    parts.add formatFloat(seconds, ffDecimal, 1) & " s"
  footer(parts, extra, opts.color)

proc runProjects(cli: CliOptions, cat: Catalog) =
  var roots: seq[string]
  for p in cli.paths:
    let abs = try: expandFilename(expandTilde(p)) except CatchableError: ""
    if abs.len == 0 or not dirExists(abs):
      fail("no such directory: " & p &
        (if DirSep in p: "" else: " (to search by name: --filter " & quoteShell(p) & ")"))
    # A directory named twice, or inside another one, is searched once.
    var covered = false
    for r in roots:
      if abs == r or abs.startsWith(r & DirSep): covered = true
    if covered: continue
    var kept: seq[string]
    for r in roots:
      if not r.startsWith(abs & DirSep): kept.add r
    roots = kept
    roots.add abs
  let s = newScanner()
  var rules: RuleSet
  for r in cat.rules: rules.addRule(r.dirs, r.markers, r.inside)
  for name in cat.skipDirs: rules.addSkip(name)
  s.setRules(rules)
  for r in roots: s.addSearch(r)
  let filters = Filters(minSize: cli.minSize, items: cli.items, safeOnly: cli.safeOnly,
                        olderDays: cli.olderDays, flat: cli.flat, text: cli.filter)
  var seconds: float
  if cli.olderDays > 0 or cli.safeOnly or cli.filter.len > 0:
    # Search first, then size only what the filters can show.
    s.findOnly = true
    seconds = runScan(s, cli.threads, cli.json)
    let sizer = newScanner()
    var sized: seq[tuple[found, root: int]]
    for i in wantedArtifacts(s, cat, roots, filters):
      sized.add (i, sizer.addRoot(s.found[i].path))
    seconds += runScan(sizer, cli.threads, cli.json)
    for pair in sized: s.found[pair.found].slot = sizer.found[pair.root].slot
  else:
    seconds = runScan(s, cli.threads, cli.json)
  var sum: Summary
  let rows = projectRows(s, cat, roots, filters, sum)
  if cli.json:
    writeJson(rows, sum, seconds)
    return
  var root = Row(label: (if roots.len == 1: tildePath(roots[0]) else: $roots.len & " directories"),
                 icon: "\u{F07B}", children: rows)
  let opts = renderOptions(cli)
  stdout.write renderTree(root, opts)
  var parts = @[humanSize(sum.bytes) & " in " & plural(sum.rows, "directory", "directories") &
                " of " & plural(sum.projects, "project", "projects")]
  if not cli.safeOnly: parts.add humanSize(sum.safeBytes) & " safe to delete"
  parts.add formatCount(sum.files) & (if sum.files == 1: " file" else: " files")
  parts.add formatFloat(seconds, ffDecimal, 1) & " s"
  footer(parts, notes(sum, cli), opts.color)

proc main() =
  var cli: CliOptions
  try:
    cli = parseArgs(commandLineParams(), readEnv())
  except ValueError:
    fail(getCurrentExceptionMsg())
  if cli.completionShell.len > 0:
    try:
      stdout.write(generateCompletion(parseShellKind(cli.completionShell)))
      quit(0)
    except ValueError:
      fail(getCurrentExceptionMsg())
  if cli.showHelp:
    stdout.write(formatUsage(categoryList()))
    quit(0)
  if cli.showVersion:
    stdout.write(VersionStr & "\n")
    quit(0)
  for c in cli.categories:
    if categoryIndex(c) == Categories.high and c != Categories[^1].id:
      fail("unknown category: " & c & " (expected one of " & categoryList() & ")")
  if cli.listCategories:
    let cat = loadCatalog()
    var tools: array[Categories.len, int]
    for t in cat.tools: inc tools[categoryIndex(t.cat)]
    for i, c in Categories:
      if tools[i] > 0:
        stdout.write(c.id.alignLeft(10) & " " & c.label.alignLeft(22) &
                     plural(tools[i], "tool", "tools") & "\n")
    quit(0)
  interrupt.install()
  when defined(macosx): refuseDownloads()
  let cat = loadCatalog()
  if cli.list: printList(cat, cli)
  elif cli.paths.len > 0: runProjects(cli, cat)
  else: runCatalog(cli, cat)

when isMainModule:
  main()
