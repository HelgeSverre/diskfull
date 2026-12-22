## Capacity of the volume that holds a path.

type VolumeInfo* = object
  ok*: bool
  total*: int64
  free*: int64         ## free right now
  purgeable*: int64    ## space the system can reclaim on demand (macOS)

when defined(windows):
  proc GetDiskFreeSpaceExW(dir: WideCString, freeToCaller, total, totalFree: ptr uint64): int32
    {.stdcall, dynlib: "kernel32", importc.}

  proc volumeInfo*(path: string): VolumeInfo =
    var freeToCaller, total, totalFree: uint64
    if GetDiskFreeSpaceExW(newWideCString(path), addr freeToCaller, addr total, addr totalFree) != 0:
      result = VolumeInfo(ok: true, total: int64(total), free: int64(freeToCaller))
else:
  import std/posix

  when defined(macosx):
    {.passL: "-framework CoreFoundation".}
    type
      CFTypeRef = pointer
      CFStringRef = pointer
    {.emit: "/*VARSECTION*/ extern void* kCFURLVolumeAvailableCapacityForImportantUsageKey;".}
    var kCFURLVolumeAvailableCapacityForImportantUsageKey {.importc, nodecl.}: CFStringRef
    proc CFURLCreateFromFileSystemRepresentation(alloc: pointer, buffer: cstring, len: clong,
                                                 isDirectory: uint8): CFTypeRef {.importc, cdecl.}
    proc CFURLCopyResourcePropertyForKey(url: CFTypeRef, key: CFStringRef, value: ptr CFTypeRef,
                                         error: pointer): uint8 {.importc, cdecl.}
    proc CFNumberGetValue(number: CFTypeRef, theType: clong, value: pointer): uint8 {.importc, cdecl.}
    proc CFRelease(cf: CFTypeRef) {.importc, cdecl.}
    const kCFNumberSInt64Type = 4

    proc importantCapacity(path: string): int64 =
      ## Free space plus what macOS would purge to make room; 0 when unknown.
      let url = CFURLCreateFromFileSystemRepresentation(nil, path.cstring, clong(path.len), 1)
      if url == nil: return 0
      var num: CFTypeRef
      if CFURLCopyResourcePropertyForKey(url, kCFURLVolumeAvailableCapacityForImportantUsageKey,
                                         addr num, nil) != 0 and num != nil:
        discard CFNumberGetValue(num, kCFNumberSInt64Type, addr result)
        CFRelease(num)
      CFRelease(url)

  proc volumeInfo*(path: string): VolumeInfo =
    var st: Statvfs
    if statvfs(path.cstring, st) != 0: return
    let unit = int64(st.f_frsize)
    result = VolumeInfo(ok: true, total: int64(st.f_blocks) * unit,
                        free: int64(st.f_bavail) * unit)
    when defined(macosx):
      let important = importantCapacity(path)
      if important > result.free: result.purgeable = important - result.free
