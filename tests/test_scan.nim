import std/[atomics, os, osproc, strutils, tempfiles, unittest]
import diskfull/scan

proc fill(path: string, bytes: int) =
  createDir(parentDir(path))
  writeFile(path, repeat('x', bytes))

proc duBytes(path: string): int64 =
  when defined(windows):
    # No allocated sizes on Windows: the scanner reports file lengths.
    for f in walkDirRec(path): result += getFileSize(f)
  else:
    result = parseBiggestInt(execProcess("du", args = ["-sk", path], options = {poUsePath}).split('\t')[0]) * 1024

proc bytesOf(s: ptr Scanner, i: int): int64 = s.found[i].slot.bytes.load

suite "sizing":
  test "totals match du, across worker counts":
    let root = createTempDir("diskfull-scan-", "")
    defer: removeDir(root)
    for d in 0 ..< 12:
      for f in 0 ..< 20:
        fill(root / ("d" & $d) / "sub" / ("f" & $f), 1000 * (f + 1))
    fill(root / "top", 123456)
    let expected = duBytes(root)
    for workers in [1, 2, 8]:
      let s = newScanner()
      let i = s.addRoot(root)
      s.start(workers)
      s.finish()
      check s.bytesOf(i) == expected
      check s.found[i].slot.files.load == 241

  when defined(posix):
    test "hard links count once and symlinks are not followed":
      let root = createTempDir("diskfull-links-", "")
      let outside = createTempDir("diskfull-outside-", "")
      defer:
        removeDir(root)
        removeDir(outside)
      fill(root / "a" / "big", 400_000)
      createDir(root / "b")
      createHardlink(root / "a" / "big", root / "b" / "same")
      fill(outside / "huge", 900_000)
      createSymlink(outside, root / "link")
      let s = newScanner()
      let i = s.addRoot(root)
      s.start(4)
      s.finish()
      check s.bytesOf(i) == duBytes(root)
      check s.bytesOf(i) < 800_000

  test "a claimed directory is left out of its parent":
    let root = createTempDir("diskfull-claim-", "")
    defer: removeDir(root)
    fill(root / "keep" / "f", 50_000)
    fill(root / "inner" / "f", 300_000)
    fill(root / "image.raw", 200_000)
    let s = newScanner()
    s.claim(root)
    s.claim(root / "inner")
    s.claimFile(root, "image.raw")
    let outer = s.addRoot(root)
    let inner = s.addRoot(root / "inner")
    let file = s.addFile(root / "image.raw")
    s.start(2)
    s.finish()
    check s.bytesOf(inner) == duBytes(root / "inner")
    check s.bytesOf(file) >= 200_000
    check s.bytesOf(outer) + s.bytesOf(inner) + s.bytesOf(file) == duBytes(root)

  test "split reports child directories as rows":
    let root = createTempDir("diskfull-split-", "")
    defer: removeDir(root)
    fill(root / "one" / "deep" / "f", 100_000)
    fill(root / "two" / "f", 40_000)
    fill(root / "loose", 10_000)
    let s = newScanner()
    let i = s.addRoot(root, split = 1)
    s.start(2)
    s.finish()
    var names: seq[string]
    var sum = s.bytesOf(i)
    for k, f in s.found:
      if f.parent == i:
        names.add f.name
        sum += s.bytesOf(k)
    check names.len == 2
    check "one" in names and "two" in names
    check sum == duBytes(root)
    check s.bytesOf(i) < 20_000

  test "a missing or unreadable root yields zero, not an error":
    let s = newScanner()
    let i = s.addRoot("/definitely/not/here")
    s.start(2)
    s.finish()
    check s.bytesOf(i) == 0

suite "wildcards":
  test "star matches any run":
    check wildMatch("*.csproj", "App.csproj")
    check wildMatch("cmake-build-*", "cmake-build-debug")
    check wildMatch("a*b*c", "aXXbYYc")
    check wildMatch("*", "")
    check not wildMatch("*.csproj", "App.csproj.user")
    check not wildMatch("build", "builds")

suite "project artifacts":
  proc search(root: string, build: proc (rs: var RuleSet)): seq[string] =
    ## Paths, relative to root, that were recognised, with the rule index.
    let s = newScanner()
    var rs: RuleSet
    build(rs)
    rs.addSkip(".git")
    rs.addSkip("*.app")
    s.setRules(rs)
    s.addSearch(root)
    s.start(4)
    s.finish()
    for f in s.found:
      if f.rule >= 0:
        result.add relativePath(f.path, root).replace('\\', '/') & " #" & $f.rule & " @" &
          relativePath(f.project, root)

  test "markers decide generic names and matches are not searched further":
    let root = createTempDir("diskfull-proj-", "")
    defer: removeDir(root)
    fill(root / "rust" / "Cargo.toml", 10)
    fill(root / "rust" / "target" / "debug" / "bin", 5000)
    fill(root / "rust" / "target" / "node_modules" / "x", 10)
    fill(root / "java" / "pom.xml", 10)
    fill(root / "java" / "target" / "classes" / "A.class", 100)
    fill(root / "notes" / "target" / "readme.txt", 100)
    fill(root / "web" / "node_modules" / "pkg" / "index.js", 100)
    fill(root / ".git" / "node_modules" / "x", 10)
    fill(root / "Tool.app" / "node_modules" / "x", 10)
    let found = search(root, proc (rs: var RuleSet) =
      rs.addRule(["node_modules"], [], [])
      rs.addRule(["target"], ["Cargo.toml"], [])
      rs.addRule(["target"], ["pom.xml"], []))
    check found.len == 3
    check "rust/target #1 @rust" in found
    check "java/target #2 @java" in found
    check "web/node_modules #0 @web" in found

  test "anchored paths, wildcard names, inside checks and self-marking directories":
    let root = createTempDir("diskfull-proj2-", "")
    defer: removeDir(root)
    fill(root / "site" / "artisan", 10)
    fill(root / "site" / "storage" / "framework" / "cache" / "data", 100)
    fill(root / "other" / "storage" / "framework" / "cache" / "data", 100)
    fill(root / "c" / "cmake-build-debug" / "CMakeCache.txt", 100)
    fill(root / "c" / "cmake-build-notes" / "x.txt", 100)
    fill(root / "py" / "myenv" / "pyvenv.cfg", 10)
    fill(root / "py" / "myenv" / "lib" / "big", 5000)
    fill(root / "net" / "App.csproj", 10)
    fill(root / "net" / "bin" / "Debug" / "app.dll", 10)
    fill(root / "plain" / "bin" / "script.sh", 10)
    fill(root / "unity" / "Library" / "x", 10)
    createDir(root / "unity" / "Assets")
    createDir(root / "unity" / "ProjectSettings")
    fill(root / "halfunity" / "Library" / "x", 10)
    createDir(root / "halfunity" / "Assets")
    let found = search(root, proc (rs: var RuleSet) =
      rs.addRule(["storage/framework/cache"], ["artisan"], [])
      rs.addRule(["cmake-build-*", "build"], [], ["CMakeCache.txt"])
      rs.addRule([".venv", "*"], [], ["pyvenv.cfg"])
      rs.addRule(["bin"], ["*.csproj"], ["Debug/", "Release/"])
      rs.addRule(["Library"], ["Assets/+ProjectSettings/"], []))
    check found.len == 5
    check "site/storage/framework/cache #0 @site" in found
    check "c/cmake-build-debug #1 @c" in found
    check "py/myenv #2 @py" in found
    check "net/bin #3 @net" in found
    check "unity/Library #4 @unity" in found
