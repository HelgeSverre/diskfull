## Parallel directory sizing.
##
## Work is split per directory. Each worker keeps a private stack of
## directories and walks it depth first; it hands half of the stack to the
## shared queue only when another worker is waiting. That keeps the lock out
## of the hot path while still spreading one deep tree over every core.
##
## A scan answers two kinds of question:
##   * size jobs add up the allocated bytes below a directory;
##   * find jobs look for project artifact directories (node_modules, target,
##     ...) and start a size job for each one they recognise.

import std/[atomics, cpuinfo, locks, os, sets, strutils, tables]
import ./dirlist

type
  Slot* = object
    ## Running totals for one reported row. Workers add to it once per
    ## directory.
    bytes*: Atomic[int64]
    files*: Atomic[int64]
    denied*: Atomic[int32]      ## directories that need root
    protected*: Atomic[int32]   ## directories behind macOS privacy protection
    newest*: Atomic[int64]

  Found* = object
    slot*: ptr Slot
    parent*: int        ## index of the row this one belongs to, -1 for roots
    path*: string
    name*: string
    rule*: int          ## project rule index, -1 for catalog rows
    project*: string    ## directory the artifact belongs to
    projectMtime*: int64
    missing*: bool

  CondPart = object
    pattern: string
    glob, dirOnly, isPath: bool

  Requirement = seq[CondPart]   ## every part must hold

  DirRule = object
    markers: seq[Requirement]   ## any one must hold, in the project directory
    inside: seq[Requirement]    ## any one must hold, in the matched directory

  RuleRef = object
    rule: int
    parents: string         ## "/storage/framework" for dir = storage/framework/cache
    depth: int

  RuleSet* = object
    rules: seq[DirRule]
    byName: Table[string, seq[RuleRef]]
    globs: seq[tuple[pattern: string, r: RuleRef]]
    selfRules: seq[int]
    selfTriggers: HashSet[string]
    skip: HashSet[string]
    skipGlobs: seq[string]

  Listing = object
    names: seq[string]
    isDir: seq[bool]

  JobKind = enum jkSize, jkFind

  Job = object
    path: string
    slot: ptr Slot
    owner: int32
    kind: JobKind
    split: int8

  Scanner* = object
    lock: Lock
    cond: Cond
    queue: seq[Job]
    active: int
    done: bool
    waiting: Atomic[int]
    foundLock: Lock
    found*: seq[Found]
    claims: HashSet[string]
    hasClaims: bool
    findOnly*: bool   ## record artifact directories without sizing them
    fileClaims: Table[string, seq[string]]
    rules: RuleSet
    linkLocks: array[64, Lock]
    linkSets: array[64, HashSet[uint64]]
    totalBytes*: Atomic[int64]
    totalFiles*: Atomic[int64]
    threads: seq[Thread[ptr Scanner]]

const MaxWorkers = 8

proc wildMatch*(pattern, s: string): bool =
  ## `*` matches any run of characters; everything else is literal.
  var p, i = 0
  var star = -1
  var mark = 0
  while i < s.len:
    if p < pattern.len and pattern[p] == '*':
      star = p
      mark = i
      inc p
    elif p < pattern.len and pattern[p] == s[i]:
      inc p
      inc i
    elif star >= 0:
      p = star + 1
      inc mark
      i = mark
    else:
      return false
  while p < pattern.len and pattern[p] == '*': inc p
  p == pattern.len

# --- project rules -----------------------------------------------------------

proc parseRequirement(spec: string): Requirement =
  ## `a+b/` means a file `a` and a directory `b`.
  for raw in spec.split('+'):
    var p = raw.strip()
    if p.len == 0: continue
    var part = CondPart()
    if p.endsWith("/"):
      part.dirOnly = true
      p.setLen(p.len - 1)
    part.pattern = p
    part.glob = '*' in p
    part.isPath = '/' in p
    result.add part

proc addRule*(rs: var RuleSet, dirs, markers, inside: openArray[string]) =
  ## Adds one project rule. `dirs` are the directory names that match it:
  ## a plain name, a wildcard name, a path anchored at the project root
  ## (`storage/framework/cache`), or `*` for any directory whose own content
  ## satisfies `inside`.
  var rule = DirRule()
  for m in markers: rule.markers.add parseRequirement(m)
  for f in inside: rule.inside.add parseRequirement(f)
  let index = rs.rules.len
  rs.rules.add rule
  for d in dirs:
    if d == "*":
      if rule.inside.len > 0:
        rs.selfRules.add index
        for c in rule.inside:
          for part in c:
            if not part.glob and not part.isPath: rs.selfTriggers.incl part.pattern
      continue
    let cut = d.rfind('/')
    let name = if cut >= 0: d[cut + 1 .. ^1] else: d
    var r = RuleRef(rule: index)
    if cut >= 0:
      r.parents = "/" & d[0 ..< cut]
      r.depth = r.parents.count('/')
      when defined(windows): r.parents = r.parents.replace('/', '\\')
    if '*' in name: rs.globs.add (name, r)
    else: rs.byName.mgetOrPut(name, @[]).add r

proc addSkip*(rs: var RuleSet, name: string) =
  ## Directories the project search never enters.
  if '*' in name: rs.skipGlobs.add name
  else: rs.skip.incl name

proc has(l: Listing, part: CondPart): bool =
  for i, n in l.names:
    if part.dirOnly and not l.isDir[i]: continue
    if (if part.glob: wildMatch(part.pattern, n) else: n == part.pattern): return true

proc listNames(dir: string): Listing =
  try:
    for kind, name in walkDir(dir, relative = true):
      result.names.add name
      result.isDir.add kind == pcDir
  except CatchableError:
    discard

proc holds(c: Requirement, dir: string, listing: var Listing, listed: var bool): bool =
  ## Whether every part of `c` exists in `dir`. The directory is listed only
  ## when a part cannot be answered with a single stat.
  for part in c:
    if part.isPath or (not listed and not part.glob):
      if part.glob: return false
      let p = dir & "/" & part.pattern
      if not (if part.dirOnly: dirExists(p) else: fileExists(p) or dirExists(p)):
        return false
    else:
      if not listed:
        listing = listNames(dir)
        listed = true
      if not listing.has(part): return false
  true

proc anyHolds(conds: seq[Requirement], dir: string, listing: var Listing,
              listed: var bool): bool =
  if conds.len == 0: return true
  for c in conds:
    if c.holds(dir, listing, listed): return true

# --- scanner -----------------------------------------------------------------

proc newScanner*(): ptr Scanner =
  result = createShared(Scanner)
  initLock(result.lock)
  initCond(result.cond)
  initLock(result.foundLock)
  for i in 0 ..< result.linkLocks.len:
    initLock(result.linkLocks[i])

proc setRules*(s: ptr Scanner, rules: sink RuleSet) =
  s.rules = rules

proc claim*(s: ptr Scanner, path: string) =
  ## A claimed directory belongs to its own row; other rows skip it.
  s.claims.incl path
  s.hasClaims = true

proc claimFile*(s: ptr Scanner, dir, name: string) =
  ## A claimed file is reported on its own; the directory row leaves it out.
  s.fileClaims.mgetOrPut(dir, @[]).add name

proc register(s: ptr Scanner, f: sink Found): int32 =
  acquire(s.foundLock)
  s.found.add f
  result = int32(s.found.len - 1)
  release(s.foundLock)

proc addRoot*(s: ptr Scanner, path: string, split = 0): int =
  ## Queues `path` for sizing. With `split > 0` its child directories are
  ## reported as rows of their own, that many levels deep.
  let slot = createShared(Slot)
  result = s.register(Found(slot: slot, parent: -1, path: path, rule: -1))
  s.queue.add Job(path: path, slot: slot, owner: int32(result), kind: jkSize,
                  split: int8(split))

proc addFile*(s: ptr Scanner, path: string): int =
  ## Records a single file (disk image, swap file) without queueing work.
  let slot = createShared(Slot)
  var size, mtime: int64
  let ok = fileAlloc(path, size, mtime)
  slot.bytes.store(size)
  slot.files.store(if ok: 1 else: 0)
  slot.newest.store(mtime)
  s.totalBytes.atomicInc(size)
  s.register(Found(slot: slot, parent: -1, path: path, rule: -1, missing: not ok))

proc addKnown*(s: ptr Scanner, path, name: string, parent: int,
               bytes, files, newest: int64, denied, protected: int): int =
  ## Records a row whose totals are already known, without queueing work.
  let slot = createShared(Slot)
  slot.bytes.store(bytes)
  slot.files.store(files)
  slot.newest.store(newest)
  slot.denied.store(int32(denied))
  slot.protected.store(int32(protected))
  s.register(Found(slot: slot, parent: parent, path: path, name: name, rule: -1))

proc addSearch*(s: ptr Scanner, path: string) =
  ## Queues `path` to be searched for project artifacts.
  s.queue.add Job(path: path, slot: nil, owner: -1, kind: jkFind)

proc firstSeen(s: ptr Scanner, fileId: uint64): bool =
  ## True the first time a hard-linked file is met, so it is counted once.
  let stripe = int((fileId * 0x9E3779B97F4A7C15'u64) shr 58)
  acquire(s.linkLocks[stripe])
  result = not s.linkSets[stripe].containsOrIncl(fileId)
  release(s.linkLocks[stripe])

proc raiseMax(a: var Atomic[int64], v: int64) =
  var cur = a.load(moRelaxed)
  while v > cur:
    if a.compareExchangeWeak(cur, v, moRelaxed, moRelaxed): break

proc sizeDir(s: ptr Scanner, job: Job, buf: pointer, local: var seq[Job]) =
  var bytes, files, newest = 0'i64
  var status: ListStatus
  let claimed = if s.fileClaims.len > 0: s.fileClaims.getOrDefault(job.path) else: @[]
  for e in entries(job.path, buf, status):
    if e.kind == ekDir:
      if e.mount: continue
      var child = newStringOfCap(job.path.len + 1 + e.nameLen)
      child.add job.path
      child.add DirSep
      child.add $e
      if s.hasClaims and child in s.claims: continue
      var slot = job.slot
      var owner = job.owner
      if job.split > 0:
        slot = createShared(Slot)
        owner = s.register(Found(slot: slot, parent: job.owner, path: child,
                                 name: $e, rule: -1))
      local.add Job(path: move(child), slot: slot, owner: owner, kind: jkSize,
                    split: max(job.split - 1, 0).int8)
    else:
      if e.links > 1 and e.kind == ekFile and not s.firstSeen(e.fileId): continue
      if claimed.len > 0 and $e in claimed: continue
      bytes += e.alloc
      inc files
      if e.mtime > newest: newest = e.mtime
  if status == lsProtected: job.slot.protected.atomicInc
  elif status == lsDenied or status == lsFailed: job.slot.denied.atomicInc
  # The directory's own blocks: zero on APFS, a block or more on ext4.
  bytes += listedDirAlloc
  if files > 0 or bytes > 0:
    job.slot.bytes.atomicInc(bytes)
    job.slot.files.atomicInc(files)
    job.slot.newest.raiseMax(newest)
    s.totalBytes.atomicInc(bytes)
    s.totalFiles.atomicInc(files)

proc matchChild(s: ptr Scanner, dir, name: string, listing: var Listing,
                project: var string): int =
  ## The first rule, in catalog order, that recognises child `name` of `dir`
  ## as an artifact directory; -1 when none does.
  template rules: untyped = s.rules
  var candidates: seq[RuleRef]
  if name in rules.byName: candidates = rules.byName[name]
  for g in rules.globs:
    if wildMatch(g.pattern, name): candidates.add g.r
  if candidates.len == 0: return -1
  var best = -1
  var childListing: Listing
  var childListed = false
  for r in candidates:
    if best >= 0 and r.rule >= best: continue
    if r.depth > 0 and not dir.endsWith(r.parents): continue
    let rule = addr rules.rules[r.rule]
    let root = if r.depth > 0: dir[0 ..< dir.len - r.parents.len] else: dir
    var ok: bool
    if r.depth == 0:
      var listed = true
      ok = anyHolds(rule.markers, dir, listing, listed)
    else:
      var rootListing: Listing
      var listed = false
      ok = anyHolds(rule.markers, root, rootListing, listed)
    if ok and rule.inside.len > 0:
      ok = anyHolds(rule.inside, dir & DirSep & name, childListing, childListed)
    if ok:
      best = r.rule
      project = root
  best

proc findDir(s: ptr Scanner, job: Job, buf: pointer, local: var seq[Job]) =
  ## Lists one directory, then decides for each child directory whether it is
  ## an artifact (size it) or source (keep searching).
  template rules: untyped = s.rules
  var listing: Listing
  var newest = 0'i64
  var triggered = false
  var status: ListStatus
  for e in entries(job.path, buf, status):
    if e.kind == ekDir and e.mount: continue
    let name = $e
    if e.kind == ekFile and e.mtime > newest: newest = e.mtime
    if rules.selfRules.len > 0 and name in rules.selfTriggers: triggered = true
    listing.names.add name
    listing.isDir.add e.kind == ekDir

  template artifact(artifactPath, artifactName: string, ruleIndex: int, projectDir: string) =
    let slot = createShared(Slot)
    let owner = s.register(Found(slot: slot, parent: -1, path: artifactPath,
                                 name: artifactName, rule: ruleIndex,
                                 project: projectDir, projectMtime: newest))
    if not s.findOnly:
      local.add Job(path: artifactPath, slot: slot, owner: owner, kind: jkSize)

  if triggered:
    # The directory's own content marks it as an artifact (a virtualenv, a
    # tagged cache directory).
    var listed = true
    for ri in rules.selfRules:
      if anyHolds(rules.rules[ri].inside, job.path, listing, listed):
        artifact(job.path, extractFilename(job.path), ri, parentDir(job.path))
        return

  for i, name in listing.names:
    if not listing.isDir[i]: continue
    var project: string
    let matched = s.matchChild(job.path, name, listing, project)
    let child = job.path & DirSep & name
    if matched >= 0:
      artifact(child, name, matched, project)
    elif name notin rules.skip:
      var skipped = false
      for g in rules.skipGlobs:
        if wildMatch(g, name):
          skipped = true
          break
      if not skipped:
        local.add Job(path: child, slot: nil, owner: -1, kind: jkFind)

proc worker(s: ptr Scanner) {.thread.} =
  {.cast(gcsafe).}:
    let buf = allocShared(BufSize)
    var local: seq[Job]
    while true:
      var job: Job
      if local.len > 0:
        job = local.pop()
      else:
        acquire(s.lock)
        while s.queue.len == 0 and not s.done:
          s.waiting.atomicInc
          wait(s.cond, s.lock)
          s.waiting.atomicDec
        if s.done:
          release(s.lock)
          break
        job = s.queue.pop()
        inc s.active
        release(s.lock)
      case job.kind
      of jkSize: sizeDir(s, job, buf, local)
      of jkFind: findDir(s, job, buf, local)
      if local.len > 1 and s.waiting.load(moRelaxed) > 0:
        # Give away the older half: those are nearer the root, so larger.
        let give = local.len div 2
        acquire(s.lock)
        for i in 0 ..< give: s.queue.add move(local[i])
        broadcast(s.cond)
        release(s.lock)
        for i in give ..< local.len: local[i - give] = move(local[i])
        local.setLen(local.len - give)
      elif local.len == 0:
        acquire(s.lock)
        dec s.active
        if s.active == 0 and s.queue.len == 0:
          s.done = true
          broadcast(s.cond)
        release(s.lock)
    deallocShared(buf)

proc defaultWorkers*(): int =
  max(1, min(countProcessors(), MaxWorkers))

proc start*(s: ptr Scanner, workers = 0) =
  let n = if workers > 0: min(workers, 64) else: defaultWorkers()
  if s.queue.len == 0: s.done = true
  s.threads = newSeq[Thread[ptr Scanner]](n)
  for i in 0 ..< n:
    createThread(s.threads[i], worker, s)

proc finished*(s: ptr Scanner): bool =
  acquire(s.lock)
  result = s.done
  release(s.lock)

proc finish*(s: ptr Scanner) =
  joinThreads(s.threads)
