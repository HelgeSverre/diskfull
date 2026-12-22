import std/[os, strutils, tempfiles, unittest]
import diskfull/paths

suite "path templates":
  test "home, variables and tokens":
    var ok: bool
    check substitute("~/x", ok) == getHomeDir().strip(leading = false, chars = {'/', '\\'}) & "/x"
    check ok
    putEnv("DISKFULL_TEST_DIR", "/opt/thing/")
    check substitute("$DISKFULL_TEST_DIR/cache", ok) == "/opt/thing/cache"
    check substitute("${DISKFULL_TEST_DIR}/cache", ok) == "/opt/thing/cache"
    check substitute("%DISKFULL_TEST_DIR%/cache", ok) == "/opt/thing/cache"
    delEnv("DISKFULL_TEST_DIR")
    discard substitute("$DISKFULL_TEST_DIR/cache", ok)
    check not ok
    when not defined(windows):
      putEnv("XDG_CACHE_HOME", "/tmp/xdg")
      check substitute("{cache}/tool", ok) == "/tmp/xdg/tool"
      delEnv("XDG_CACHE_HOME")
      check substitute("{cache}/tool", ok) == getHomeDir() & ".cache/tool"

  test "unset variables and relative paths name nothing":
    check expandPath("$DISKFULL_NOT_SET/x").len == 0
    check expandPath(".turbo").len == 0
    check expandPath("/definitely/not/here").len == 0

  test "wildcards expand to existing entries":
    let root = createTempDir("diskfull-paths-", "")
    defer: removeDir(root)
    for d in ["app-1/cache", "app-2/cache", "app-3/other", "tool/cache"]:
      createDir(root / d)
    writeFile(root / "app-9", "a file, not a directory")
    let found = expandPath(root & "/app-*/cache")
    check found.len == 2
    check root / "app-1" / "cache" in found
    check root / "app-2" / "cache" in found
    check expandPath(root & "/*").len == 5
    check expandPath(root & "/tool/cache") == @[root / "tool" / "cache"]

  test "home is shortened for display":
    let home = getHomeDir().strip(leading = false, chars = {'/', '\\'})
    check tildePath(home / "x") == "~" & DirSep & "x"
    check tildePath(home) == "~"
    check tildePath("/opt/x") == "/opt/x"
    check tildePath(home & "other") == home & "other"
