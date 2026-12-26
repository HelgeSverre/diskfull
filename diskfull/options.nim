import std/[os, strutils]
import ./render

type
  ArgKind* = enum
    akNone,
    akInt,
    akString,
    akChoice

  OptionSpec* = object
    shortName*: string
    longName*: string
    aliases*: seq[string]
    description*: string
    argKind*: ArgKind
    argName*: string
    choices*: seq[string]
    repeatable*: bool

  EnvOptions* = object
    ## Raw environment values are validated only when no CLI flag overrides them.
    theme*, depth*, icons*, color*, minSize*, items*: string
    noColor*: bool

  Setting = enum
    sDepth, sIcons, sColor, sTheme, sMinSize, sItems

  CliOptions* = object
    paths*: seq[string]       ## project roots; empty means the catalog scan
    categories*: seq[string]
    filter*: string           ## show only what contains this text
    listCategories*: bool      ## `-c` without a value
    minSize*: int64
    depth*: int               ## -1 means unlimited
    items*: int               ## child rows shown per location; -1 means all
    olderDays*: int
    threads*: int
    safeOnly*: bool
    info*: bool
    flat*: bool
    json*: bool
    list*: bool
    refresh*: bool
    icons*: bool
    colorMode*: ColorMode
    theme*: ColorTheme
    showHelp*: bool
    showVersion*: bool
    completionShell*: string

const
  ColorChoices* = @["auto", "always", "never"]
  ThemeChoices* = @["blue", "purple", "green", "red", "orange", "yellow", "rainbow"]
  ShellChoices* = @["zsh", "bash", "fish", "nu"]
  DefaultMinSize* = 100 * 1024 * 1024
  DefaultItems* = 5

const OptionSpecs*: seq[OptionSpec] = @[
  OptionSpec(shortName: "-c", longName: "--category", description: "show only this category (repeatable); no name lists them", argKind: akString, argName: "name", repeatable: true),
  OptionSpec(shortName: "-f", longName: "--filter", description: "show only what has this text in its name or path", argKind: akString, argName: "text"),
  OptionSpec(shortName: "-m", longName: "--min-size", description: "hide rows smaller than this, e.g. 500M or 2G (default 100M)", argKind: akString, argName: "size"),
  OptionSpec(shortName: "-a", longName: "--all", description: "show every row, whatever its size", argKind: akNone),
  OptionSpec(shortName: "-L", longName: "--depth", description: "limit tree depth", argKind: akInt, argName: "n"),
  OptionSpec(shortName: "-n", longName: "--items", description: "child rows per location; -1 means all (default 5)", argKind: akInt, argName: "n"),
  OptionSpec(shortName: "-s", longName: "--safe", description: "show only what is safe to delete", argKind: akNone),
  OptionSpec(shortName: "-i", longName: "--info", description: "explain each row and show its cleanup command, if any", argKind: akNone),
  OptionSpec(longName: "--flat", description: "one sorted list instead of a tree", argKind: akNone),
  OptionSpec(longName: "--older", description: "projects untouched for at least this many days", argKind: akInt, argName: "days"),
  OptionSpec(longName: "--json", description: "machine-readable output", argKind: akNone),
  OptionSpec(shortName: "-r", longName: "--refresh", description: "scan again instead of reusing the last scan (kept 30 minutes)", argKind: akNone),
  OptionSpec(longName: "--list", description: "list the catalog without scanning", argKind: akNone),
  OptionSpec(shortName: "-j", longName: "--threads", description: "scanner threads", argKind: akInt, argName: "n"),
  OptionSpec(longName: "--icons", description: "enable nerd-font icons (default)", argKind: akNone),
  OptionSpec(longName: "--no-icons", description: "disable nerd-font icons", argKind: akNone),
  OptionSpec(longName: "--color", description: "colorize: auto, always, or never", argKind: akChoice, argName: "when", choices: ColorChoices),
  OptionSpec(longName: "--no-color", description: "alias for --color=never", argKind: akNone),
  OptionSpec(longName: "--theme", description: "blue, purple, green, red, orange, yellow, or rainbow", argKind: akChoice, argName: "name", choices: ThemeChoices),
  OptionSpec(longName: "--completions", aliases: @["--completion"], description: "generate shell completion script (zsh, bash, fish, nu)", argKind: akChoice, argName: "shell", choices: ShellChoices),
  OptionSpec(shortName: "-h", longName: "--help", description: "show this help", argKind: akNone),
  OptionSpec(shortName: "-v", longName: "--version", description: "print version", argKind: akNone)
]

proc findSpec*(name: string): (bool, OptionSpec) =
  for s in OptionSpecs:
    if s.longName == name or (s.shortName.len > 0 and s.shortName == name):
      return (true, s)
    for a in s.aliases:
      if a == name:
        return (true, s)
  return (false, OptionSpec())

proc formatOption*(spec: OptionSpec): string =
  var flagPart = "  "
  if spec.shortName.len > 0:
    flagPart.add spec.shortName & ", " & spec.longName
  else:
    flagPart.add "    " & spec.longName
  if spec.argName.len > 0:
    flagPart.add " <" & spec.argName & ">"
  if flagPart.len < 25:
    flagPart.add repeat(' ', 25 - flagPart.len)
  else:
    flagPart.add "  "
  result = flagPart & spec.description

proc formatUsage*(categories: string): string =
  result = "diskfull — shows where your disk space went.\n\n" &
           "Usage:\n" &
           "  diskfull [options]           known locations on this machine\n" &
           "  diskfull [options] <dir>...  build output and dependencies of the projects in <dir>\n\n" &
           "Options:\n"
  for spec in OptionSpecs:
    result.add formatOption(spec) & "\n"
  result.add "\nCategories:\n  " & categories & "\n"
  result.add "\nEnvironment (CLI flags override these defaults):\n" &
    "  DISKFULL_MIN_SIZE     smallest row shown (100M)\n" &
    "  DISKFULL_DEPTH        tree depth; -1 means unlimited (-1)\n" &
    "  DISKFULL_ITEMS        child rows per location; -1 means all (5)\n" &
    "  DISKFULL_ICONS        show nerd-font icons (true)\n" &
    "  DISKFULL_COLOR        auto, always, or never (auto)\n" &
    "  DISKFULL_COLOR_THEME  starting color theme (rainbow)\n" &
    "  NO_COLOR              any nonempty value disables color\n"

proc readEnv*(): EnvOptions =
  EnvOptions(theme: getEnv("DISKFULL_COLOR_THEME"), depth: getEnv("DISKFULL_DEPTH"),
    icons: getEnv("DISKFULL_ICONS"), color: getEnv("DISKFULL_COLOR"),
    minSize: getEnv("DISKFULL_MIN_SIZE"), items: getEnv("DISKFULL_ITEMS"),
    noColor: getEnv("NO_COLOR").len > 0)

proc parseSize*(value, source: string): int64 =
  ## Accepts a number with an optional K, M, G or T suffix (powers of 1024).
  var v = value.strip().toUpperAscii
  if v.endsWith("IB"): v.setLen(v.len - 2)
  elif v.endsWith("B"): v.setLen(v.len - 1)
  var mult = 1'i64
  if v.len > 0:
    case v[^1]
    of 'K': mult = 1024
    of 'M': mult = 1024 * 1024
    of 'G': mult = 1024 * 1024 * 1024
    of 'T': mult = 1024'i64 * 1024 * 1024 * 1024
    else: discard
    if mult > 1: v.setLen(v.len - 1)
  try:
    let f = parseFloat(v.strip())
    if f < 0: raise newException(ValueError, "")
    result = int64(f * float(mult))
  except ValueError:
    raise newException(ValueError, "invalid " & source & ": " & value &
      " (expected a size such as 500M or 2G)")

proc parseCount(value, source: string, lowest: int): int =
  try:
    result = parseInt(value)
  except ValueError:
    raise newException(ValueError, "invalid " & source & ": " & value &
      " (expected an integer >= " & $lowest & ")")
  if result < lowest:
    raise newException(ValueError, "invalid " & source & ": " & value &
      " (expected an integer >= " & $lowest & ")")

proc envBool(value, name: string, fallback: bool): bool =
  case value.toLowerAscii()
  of "": fallback
  of "0", "false", "no", "off": false
  of "1", "true", "yes", "on": true
  else:
    raise newException(ValueError, "invalid " & name & ": " & value &
      " (expected 1, 0, true, false, yes, no, on, or off)")

proc applyEnv(opts: var CliOptions, env: EnvOptions, explicit: set[Setting]) =
  if sIcons notin explicit:
    opts.icons = envBool(env.icons, "DISKFULL_ICONS", opts.icons)
  if sDepth notin explicit and env.depth.len > 0:
    opts.depth = parseCount(env.depth, "DISKFULL_DEPTH", -1)
  if sItems notin explicit and env.items.len > 0:
    opts.items = parseCount(env.items, "DISKFULL_ITEMS", -1)
  if sMinSize notin explicit and env.minSize.len > 0:
    opts.minSize = parseSize(env.minSize, "DISKFULL_MIN_SIZE")
  if sColor notin explicit:
    if env.noColor:
      opts.colorMode = cmNever
    elif env.color.len > 0:
      try:
        opts.colorMode = parseColorMode(env.color)
      except ValueError:
        raise newException(ValueError, "invalid DISKFULL_COLOR: " & env.color &
          " (expected auto, always, or never)")
  if sTheme notin explicit:
    try:
      opts.theme = parseColorTheme(env.theme)
    except ValueError:
      raise newException(ValueError, "invalid DISKFULL_COLOR_THEME: " & env.theme &
        " (expected blue, purple, green, red, orange, yellow, or rainbow)")

proc parseShell*(s: string): string =
  case s.toLowerAscii()
  of "zsh", "bash", "fish":
    result = s.toLowerAscii()
  of "nu", "nushell":
    result = "nu"
  else:
    raise newException(ValueError, "unsupported shell '" & s & "' (expected zsh, bash, fish, or nu)")

proc parseArgs*(argv: seq[string], env = EnvOptions()): CliOptions =
  result.depth = -1
  result.items = DefaultItems
  result.minSize = DefaultMinSize
  result.icons = true
  result.colorMode = cmAuto
  result.theme = ctRainbow
  var explicit: set[Setting]
  var i = 0
  while i < argv.len:
    let a = argv[i]
    if a.len > 1 and a[0] == '-':
      var flag = a
      var val = ""
      var hasVal = false
      if a.startsWith("--"):
        let eqIdx = a.find('=')
        if eqIdx >= 0:
          flag = a[0 ..< eqIdx]
          val = a[eqIdx + 1 .. ^1]
          hasVal = true

      let (found, spec) = findSpec(flag)
      if not found:
        raise newException(ValueError, "unknown option: " & a)

      var argVal = ""
      if spec.argKind == akNone:
        if hasVal:
          raise newException(ValueError, "unknown option: " & a)
      else:
        if hasVal:
          argVal = val
        else:
          if spec.longName == "--category" and
              (i + 1 >= argv.len or argv[i + 1].startsWith("-")):
            # Without a value the flag lists the categories to choose from.
            result.listCategories = true
            inc i
            continue
          inc i
          if i >= argv.len:
            raise newException(ValueError, "missing value for " & flag)
          argVal = argv[i]

      case spec.longName
      of "--category":
        for part in argVal.split(','):
          if part.strip().len > 0: result.categories.add part.strip().toLowerAscii
      of "--filter":
        result.filter = argVal.strip()
        if result.filter.len == 0:
          raise newException(ValueError, "missing value for " & flag)
      of "--min-size":
        result.minSize = parseSize(argVal, "--min-size")
        explicit.incl sMinSize
      of "--all":
        result.minSize = 0
        result.items = -1
        explicit.incl sMinSize
        explicit.incl sItems
      of "--depth":
        result.depth = parseCount(argVal, "--depth", -1)
        explicit.incl sDepth
      of "--items":
        result.items = parseCount(argVal, "--items", -1)
        explicit.incl sItems
      of "--safe": result.safeOnly = true
      of "--info": result.info = true
      of "--flat": result.flat = true
      of "--older": result.olderDays = parseCount(argVal, "--older", 0)
      of "--json": result.json = true
      of "--list": result.list = true
      of "--refresh": result.refresh = true
      of "--threads": result.threads = parseCount(argVal, "--threads", 1)
      of "--icons":
        result.icons = true
        explicit.incl sIcons
      of "--no-icons":
        result.icons = false
        explicit.incl sIcons
      of "--color":
        result.colorMode = parseColorMode(argVal)
        explicit.incl sColor
      of "--no-color":
        result.colorMode = cmNever
        explicit.incl sColor
      of "--theme":
        result.theme = parseColorTheme(argVal)
        explicit.incl sTheme
      of "--help": result.showHelp = true
      of "--version": result.showVersion = true
      of "--completions": result.completionShell = parseShell(argVal)
      else: discard
    else:
      result.paths.add a
    inc i

  # A search shows every match, however small, unless a size is asked for.
  if result.filter.len > 0 and sMinSize notin explicit:
    result.minSize = 0
    explicit.incl sMinSize

  # Informational commands work even when persistent preferences are invalid.
  if not result.showHelp and not result.showVersion and result.completionShell.len == 0:
    applyEnv(result, env, explicit)
