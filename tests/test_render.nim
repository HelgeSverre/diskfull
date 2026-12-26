import std/[strutils, unicode, unittest]
import diskfull/[options, render, report]

proc sample(): Row =
  Row(label: "/", detail: "500 GB · 20 GB free", children: @[
    Row(label: "JavaScript", group: true, bytes: 5_000_000_000, children: @[
      Row(label: "npm", detail: "Download cache", group: true, bytes: 3_000_000_000,
          verdict: vSafe, path: "~/.npm/_cacache", note: "Downloaded again.",
          clean: "npm cache clean --force"),
      Row(label: "Bun", group: true, bytes: 2_000_000_000, verdict: vCheck,
          path: "~/.bun/install/global")]),
    Row(label: "Mail", bytes: 0, verdict: vKeep, access: acProtected, path: "~/Library/Mail")])

suite "tree rendering":
  test "columns line up and carry verdict and path":
    let text = renderTree(sample(), RenderOptions(termWidth: 100000, depth: -1))
    let lines = text.strip().splitLines
    check lines[0] == "/  500 GB · 20 GB free"
    check lines.len == 5
    check lines[2].contains("npm · Download cache")
    check lines[2].contains("2.7 GB  safe   ~/.npm/_cacache")
    check lines[3].contains("1.8 GB  check  ~/.bun/install/global")
    check lines[4].contains("no access")
    check lines[2][0 ..< lines[2].find("2.7 GB")].runeLen ==
      lines[3][0 ..< lines[3].find("1.8 GB")].runeLen
    check "\e[" notin text

  test "depth limits the tree":
    let text = renderTree(sample(), RenderOptions(termWidth: 100000, depth: 1))
    check text.strip().splitLines.len == 3
    check "npm" notin text

  test "info adds the note and the cleanup command":
    let text = renderTree(sample(), RenderOptions(termWidth: 100000, depth: -1, info: true))
    check "Downloaded again." in text
    check "$ npm cache clean --force" in text

  test "color wraps text in escapes without changing alignment":
    let plain = renderTree(sample(), RenderOptions(termWidth: 100000, depth: -1))
    let colored = renderTree(sample(), RenderOptions(termWidth: 100000, depth: -1, color: true))
    var stripped = ""
    var i = 0
    while i < colored.len:
      if colored[i] == '\e':
        while colored[i] != 'm': inc i
      else: stripped.add colored[i]
      inc i
    check stripped == plain

  test "a narrow terminal shortens labels and paths":
    let text = renderTree(sample(), RenderOptions(termWidth: 60, depth: -1))
    for line in text.strip().splitLines:
      check line.runeLen <= 60

  test "paths are shortened in the middle":
    check elidePath("~/Library/Application Support/com.tinyapp.DBngin/Engines", 30) ==
      "~/Library/Application…/Engines"
    check elidePath("~/short", 30) == "~/short"

suite "options":
  test "sizes":
    check parseSize("500M", "x") == 500 * 1024 * 1024
    check parseSize("2G", "x") == 2'i64 * 1024 * 1024 * 1024
    check parseSize("1.5k", "x") == 1536
    check parseSize("10", "x") == 10
    check parseSize("3GB", "x") == 3'i64 * 1024 * 1024 * 1024
    expect ValueError: discard parseSize("big", "x")

  test "flags, categories and paths":
    let o = parseArgs(@["-c", "js,lang", "--category=ai", "-m", "1G", "-L", "2", "--safe",
                        "-i", "~/code", "/tmp"])
    check o.categories == @["js", "lang", "ai"]
    check not o.listCategories
    check parseArgs(@["-c"]).listCategories
    check parseArgs(@["--category", "--all"]).listCategories
    check parseArgs(@["--category", "--all"]).minSize == 0
    check o.minSize == 1024 * 1024 * 1024
    check o.depth == 2
    check o.safeOnly and o.info
    check o.paths == @["~/code", "/tmp"]

  test "a filter shows small matches unless a size is given":
    check parseArgs(@["--filter", "junie"]).filter == "junie"
    check parseArgs(@["-f", "junie"], EnvOptions(minSize: "5G")).minSize == 0
    check parseArgs(@["-f", "junie"]).items == DefaultItems
    check parseArgs(@["-f", "junie", "-m", "1G"]).minSize == 1024 * 1024 * 1024
    expect ValueError: discard parseArgs(@["--filter="])

  test "defaults, --all and environment":
    check parseArgs(@[]).minSize == DefaultMinSize
    check parseArgs(@[]).items == DefaultItems
    let all = parseArgs(@["-a"], EnvOptions(minSize: "5G"))
    check all.minSize == 0 and all.items == -1
    let env = parseArgs(@[], EnvOptions(minSize: "5G", icons: "off", depth: "1"))
    check env.minSize == 5'i64 * 1024 * 1024 * 1024
    check not env.icons
    check env.depth == 1
    check parseArgs(@["--icons"], EnvOptions(icons: "off")).icons
    check parseArgs(@[], EnvOptions(noColor: true, color: "always")).colorMode == cmNever
    check parseArgs(@["--color=always"], EnvOptions(noColor: true)).colorMode == cmAlways
    expect ValueError: discard parseArgs(@["--nope"])
    expect ValueError: discard parseArgs(@[], EnvOptions(icons: "maybe"))
    check parseArgs(@["--help"], EnvOptions(icons: "maybe")).showHelp

suite "ages":
  test "time since last work":
    let now = 1_800_000_000'i64
    check ageOf(now - 3600, now) == "today"
    check ageOf(now - 5 * 86400, now) == "5 d"
    check ageOf(now - 30 * 86400, now) == "4 w"
    check ageOf(now - 200 * 86400, now) == "6 mo"
    check ageOf(now - 800 * 86400, now) == "2 y"
    check ageOf(0, now) == ""
