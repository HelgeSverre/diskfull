import std/[os, strutils]

switch("path", ".")
switch("threads", "on")
switch("mm", "arc")
# Paths and results move between scanner threads; the system allocator makes
# that free of per-thread heap bookkeeping.
switch("define", "useMalloc")

# Tests live in tests/ but import diskfull/*; keep their binaries out of the tree.
if projectDir().endsWith("tests"):
  switch("outdir", projectDir() / ".." / "bin" / "tests")
