import std/strutils

version       = staticRead("VERSION").strip()
author        = "Helge Sverre"
description   = "Shows where your disk space went: caches, toolchains, images, models and build output"
license       = "MIT"
bin           = @["diskfull"]
binDir        = "bin"
skipDirs      = @["tests", "scripts"]
skipFiles     = @["justfile"]

requires "nim >= 2.0.0"
