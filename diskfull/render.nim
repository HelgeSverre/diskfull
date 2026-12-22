import std/[strutils, unicode]
import ./util

type
  ColorMode* = enum
    cmAuto, cmAlways, cmNever

  ColorTheme* = enum
    ctRainbow, ctBlue, ctPurple, ctGreen, ctRed, ctOrange, ctYellow

  Verdict* = enum
    vNone      ## a group of rows
    vSafe      ## regenerated automatically
    vCheck     ## costly to rebuild, or holds chosen content
    vKeep      ## user data

  Access* = enum
    acOk
    acProtected   ## macOS privacy protection
    acRoot        ## needs root

  Row* = ref object
    label*: string
    detail*: string
    icon*: string
    bytes*: int64
    files*: int64
    verdict*: Verdict
    access*: Access
    age*: string
    path*: string
    paths*: seq[string]
    note*: string
    clean*: string
    group*: bool        ## category or tool: drawn in the depth color
    faint*: bool        ## a summary such as "12 more"
    children*: seq[Row]

  RenderOptions* = object
    color*: bool
    theme*: ColorTheme
    icons*: bool
    info*: bool
    termWidth*: int
    depth*: int         ## -1 means unlimited

  Line = object
    text: string
    width: int
    row: Row
    plain: bool         ## an info line: no columns

const
  DimGray* = "\e[38;2;110;115;125m"
  Green* = "\e[38;2;85;200;120m"
  Cyan* = "\e[38;2;96;188;202m"
  Red* = "\e[38;2;255;100;95m"
  Amber* = "\e[38;2;255;180;80m"
  SizeWidth = 9
  VerdictWidth = 5

proc parseColorMode*(value: string): ColorMode =
  case value.toLowerAscii
  of "auto": cmAuto
  of "always": cmAlways
  of "never": cmNever
  else:
    raise newException(ValueError,
      "invalid color mode: " & value & " (expected auto, always, or never)")

proc colorEnabled*(mode: ColorMode, tty: bool): bool =
  case mode
  of cmAuto: tty
  of cmAlways: true
  of cmNever: false

proc parseColorTheme*(value: string): ColorTheme =
  case value.toLowerAscii
  of "", "default", "rainbow": ctRainbow
  of "blue": ctBlue
  of "purple": ctPurple
  of "green": ctGreen
  of "red": ctRed
  of "orange": ctOrange
  of "yellow": ctYellow
  else:
    raise newException(ValueError, "invalid color theme: " & value &
      " (expected blue, purple, green, red, orange, yellow, or rainbow)")

proc themeHue(theme: ColorTheme, depth: int): float =
  let d = min(depth, 12)
  let base = case theme
    of ctRainbow, ctBlue: 215
    of ctPurple: 275
    of ctGreen: 135
    of ctRed: 355
    of ctOrange: 25
    of ctYellow: 50
  float((base + d * 32) mod 360)

proc connectorColor(theme: ColorTheme, depth: int): string =
  let (r, g, b) = hslToRgb(theme.themeHue(depth), 0.55, 0.62)
  rgb(r, g, b)

proc groupColor(theme: ColorTheme, depth: int): string =
  let (r, g, b) = hslToRgb(theme.themeHue(depth), 0.5, 0.72)
  rgb(r, g, b)

proc verdictWord*(v: Verdict): string =
  case v
  of vNone: ""
  of vSafe: "safe"
  of vCheck: "check"
  of vKeep: "keep"

proc verdictColor(v: Verdict): string =
  case v
  of vSafe: Green
  of vCheck: Amber
  of vKeep: Red
  of vNone: ""

proc sizeColor(bytes: int64): string =
  const GB = 1024'i64 * 1024 * 1024
  if bytes >= 10 * GB: Red
  elif bytes >= GB: Amber
  else: ""

proc truncateRun*(s: string, maxW: int): (string, int) =
  if maxW <= 0: return ("", 0)
  var w = 0
  var i = 0
  while i < s.len:
    let l = runeLenAt(s, i)
    if l <= 0: inc i; continue
    let cw = runeWidth(runeAt(s, i))
    if w + cw > maxW:
      if w > 0:
        let cut = s[0 ..< i]
        if w + 1 <= maxW: return (cut & "…", w + 1)
        return (cut, w)
      return ("…", 1)
    inc w, cw
    inc i, l
  (s, w)

proc elidePath*(p: string, maxW: int): string =
  ## Shortens a path in the middle so both ends stay readable.
  if displayWidth(p) <= maxW: return p
  if maxW < 8: return truncateRun(p, maxW)[0]
  let tailStart = p.rfind({'/', '\\'})
  if tailStart <= 0: return truncateRun(p, maxW)[0]
  var tail = p[tailStart .. ^1]
  if displayWidth(tail) > maxW - 4:
    return truncateRun(p, maxW)[0]
  let (head, _) = truncateRun(p[0 ..< tailStart], maxW - displayWidth(tail) - 1)
  (if head.endsWith("…"): head else: head & "…") & tail

proc styled(color: bool, txt: string, fg = "", dim = false, bold = false): string =
  if not color or (fg.len == 0 and not dim and not bold): return txt
  result = fg
  if bold: result.add "\e[1m"
  if dim: result.add "\e[2m"
  result.add txt
  result.add AnsiReset

proc addChunk(l: var Line, color: bool, txt: string, fg = "", dim = false, bold = false) =
  if txt.len == 0: return
  l.text.add styled(color, txt, fg, dim, bold)
  l.width += displayWidth(txt)

proc emitRow(r: Row, prefix: Line, isLast: bool, depth: int, opts: RenderOptions,
             lines: var seq[Line], labelBudget: int) =
  var line = prefix
  line.row = r
  let connector = if opts.color: connectorColor(opts.theme, depth) else: ""
  line.addChunk(opts.color, if isLast: "└── " else: "├── ", connector)
  let color = if r.group and opts.color: groupColor(opts.theme, depth) else: ""
  if opts.icons and r.icon.len > 0:
    line.addChunk(opts.color, r.icon & " ", color, bold = true)
  let (label, _) = truncateRun(r.label, max(labelBudget - line.width, 6))
  line.addChunk(opts.color, label, color, dim = r.faint, bold = r.group)
  if r.detail.len > 0:
    let room = labelBudget - line.width - 1
    if room >= 10:
      line.addChunk(opts.color, " · " & truncateRun(r.detail, room - 2)[0], dim = true)
  lines.add line
  var childPrefix = prefix
  childPrefix.row = nil
  if isLast: childPrefix.addChunk(opts.color, "    ")
  else: childPrefix.addChunk(opts.color, "│   ", connector)
  if opts.info:
    template infoLine(text: string, fg = "") =
      # Notes wrap at the terminal edge, keeping the tree prefix on each line.
      block:
        var indent = childPrefix
        indent.plain = true
        indent.addChunk(opts.color, "  ")
        let room = max(min(opts.termWidth, 160) - indent.width, 30)
        var current = ""
        for word in strutils.splitWhitespace(text):
          if current.len > 0 and displayWidth(current) + 1 + displayWidth(word) > room:
            var l = indent
            l.addChunk(opts.color, current, fg, dim = fg.len == 0)
            lines.add l
            current = ""
          if current.len > 0: current.add ' '
          current.add word
        if current.len > 0:
          var l = indent
          l.addChunk(opts.color, current, fg, dim = fg.len == 0)
          lines.add l
    if r.note.len > 0: infoLine(r.note)
    if r.clean.len > 0: infoLine("$ " & r.clean, Cyan)
    if r.paths.len > 1:
      for p in r.paths[1 .. ^1]: infoLine(p)
  if opts.depth >= 0 and depth + 1 >= opts.depth: return
  for i, c in r.children:
    emitRow(c, childPrefix, i == r.children.high, depth + 1, opts, lines, labelBudget)

proc accessWord*(a: Access): string =
  case a
  of acOk: ""
  of acProtected: "no access"
  of acRoot: "needs root"

proc renderTree*(root: Row, opts: RenderOptions): string =
  ## Draws `root` and its children as a tree with aligned size, verdict, age
  ## and path columns.
  var lines: seq[Line]
  var head = Line()
  let rootColor = if opts.color: groupColor(opts.theme, 0) else: ""
  if opts.icons and root.icon.len > 0:
    head.addChunk(opts.color, root.icon & " ", rootColor, bold = true)
  head.addChunk(opts.color, root.label, rootColor, bold = true)
  if root.detail.len > 0:
    head.addChunk(opts.color, "  " & root.detail, dim = true)
  head.plain = true
  lines.add head

  var hasAge, hasVerdict, hasPath = false
  proc survey(r: Row, depth: int) =
    if r.age.len > 0: hasAge = true
    if r.verdict != vNone: hasVerdict = true
    if r.path.len > 0: hasPath = true
    if opts.depth >= 0 and depth + 1 >= opts.depth: return
    for c in r.children: survey(c, depth + 1)
  for c in root.children: survey(c, 0)

  const AgeWidth = 6
  var tailWidth = 2 + SizeWidth
  if hasVerdict: tailWidth += 2 + VerdictWidth
  if hasAge: tailWidth += 2 + AgeWidth
  let pathRoom = if hasPath: 2 + 24 else: 0
  let labelBudget = min(max(opts.termWidth - tailWidth - pathRoom, 24), 64)
  if opts.depth != 0:
    let prefix = Line()
    for i, c in root.children:
      emitRow(c, prefix, i == root.children.high, 0, opts, lines, labelBudget)

  var labelCol = 0
  for l in lines:
    if not l.plain and l.width > labelCol: labelCol = l.width
  for l in lines:
    result.add l.text
    if l.plain or l.row == nil:
      result.add '\n'
      continue
    let r = l.row
    result.add spaces(labelCol - l.width + 2)
    let size = humanSize(r.bytes)
    result.add spaces(max(SizeWidth - size.len, 0))
    result.add styled(opts.color, size, sizeColor(r.bytes), dim = r.faint)
    var used = labelCol + 2 + SizeWidth
    var pending = 0
    template cell(text, fg: string, width: int, dim = false) =
      if text.len > 0:
        result.add spaces(pending + 2)
        result.add styled(opts.color, text, fg, dim)
        pending = width - displayWidth(text)
      else:
        pending += 2 + width
      used += 2 + width
    if hasVerdict: cell(verdictWord(r.verdict), verdictColor(r.verdict), VerdictWidth)
    if hasAge: cell(r.age, "", AgeWidth, dim = true)
    if r.access != acOk:
      result.add spaces(pending + 2)
      result.add styled(opts.color, accessWord(r.access), Red)
      pending = 0
      used += 2 + accessWord(r.access).len
    if r.path.len > 0:
      let room = opts.termWidth - used - 2
      if room >= 12:
        result.add spaces(pending + 2)
        result.add styled(opts.color, elidePath(r.path, room), DimGray)
    result.add '\n'
