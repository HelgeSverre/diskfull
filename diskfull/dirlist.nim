## Directory enumeration that returns everything the scanner needs about each
## entry in as few system calls as the platform allows.
##
## macOS: `getattrlistbulk` returns name, type, allocated size, link count,
## file id and modification time for a whole directory per call.
## Other POSIX systems: `readdir` plus one `fstatat` per entry.
## Windows: the standard directory walker with logical file sizes.

type
  EntryKind* = enum ekFile, ekDir, ekLink, ekOther

  Entry* = object
    name*: cstring      ## valid only inside the iteration body
    nameLen*: int
    kind*: EntryKind
    alloc*: int64       ## bytes allocated on disk
    links*: uint32      ## hard link count; dedupe when > 1
    fileId*: uint64
    mtime*: int64       ## seconds since the epoch
    mount*: bool        ## directory is a mount point

  ListStatus* = enum
    lsOk, lsMissing, lsFailed
    lsCloud       ## cloud-only folder that was not downloaded
    lsDenied      ## needs root
    lsProtected   ## macOS privacy protection; needs Full Disk Access

const BufSize* = 256 * 1024

var listedDirAlloc* {.threadvar.}: int64
  ## Blocks held by the directory `entries` listed last on this thread.
  ## Zero on APFS and wherever the backend cannot tell.

proc `$`*(e: Entry): string =
  result = newString(e.nameLen)
  if e.nameLen > 0:
    copyMem(addr result[0], e.name, e.nameLen)

proc nameIs*(e: Entry, s: string): bool {.inline.} =
  e.nameLen == s.len and (s.len == 0 or equalMem(e.name, unsafeAddr s[0], s.len))

when defined(posix):
  import std/posix

  proc statusFromErrno(): ListStatus =
    let e = errno
    if e == EPERM: lsProtected
    elif e == EDEADLK: lsCloud
    elif e == EACCES: lsDenied
    elif e == ENOENT or e == ENOTDIR or e == ELOOP: lsMissing
    else: lsFailed

when defined(macosx) and not defined(diskfullPortable):

  const
    ATTR_BIT_MAP_COUNT = 5'u16
    ATTR_CMN_NAME = 0x00000001'u32
    ATTR_CMN_OBJTYPE = 0x00000008'u32
    ATTR_CMN_MODTIME = 0x00000400'u32
    ATTR_CMN_FILEID = 0x02000000'u32
    ATTR_CMN_ERROR = 0x20000000'u32
    ATTR_CMN_RETURNED_ATTRS = 0x80000000'u32
    ATTR_DIR_MOUNTSTATUS = 0x00000004'u32
    ATTR_FILE_LINKCOUNT = 0x00000001'u32
    ATTR_FILE_ALLOCSIZE = 0x00000004'u32
    DIR_MNTSTATUS_MNTPOINT = 0x00000001'u32
    FSOPT_PACK_INVAL_ATTRS = 0x00000008'u64
    VREG = 1'u32
    VDIR = 2'u32
    VLNK = 5'u32
    O_NOFOLLOW_MAC = 0x00000100.cint
    O_DIRECTORY_MAC = 0x00100000.cint
    O_CLOEXEC_MAC = 0x01000000.cint

  type AttrList {.packed.} = object
    bitmapcount: uint16
    reserved: uint16
    commonattr: uint32
    volattr: uint32
    dirattr: uint32
    fileattr: uint32
    forkattr: uint32

  proc getattrlistbulk(fd: cint, alist: pointer, buf: pointer,
                       bufsize: csize_t, opts: uint64): cint {.importc, header: "<unistd.h>".}

  template rd32(p: pointer, off: int): uint32 =
    cast[ptr uint32](cast[uint](p) + uint(off))[]
  template rd64(p: pointer, off: int): uint64 =
    cast[ptr uint64](cast[uint](p) + uint(off))[]

  # Record layout for the attributes requested below. Directory attributes are
  # packed only for directories and file attributes only for files:
  #    0  u32  record length
  #    4  5*u32 returned attribute set (common, vol, dir, file, fork)
  #   24  u32  error                    ATTR_CMN_ERROR
  #   28  i32,u32  name offset, length  ATTR_CMN_NAME (offset from byte 28)
  #   36  u32  object type              ATTR_CMN_OBJTYPE
  #   40  i64,i64  modification time    ATTR_CMN_MODTIME
  #   56  u64  file id                  ATTR_CMN_FILEID
  #   64  u32  mount status             ATTR_DIR_MOUNTSTATUS   (directories)
  #   64  u32  link count               ATTR_FILE_LINKCOUNT    (files)
  #   68  i64  allocated size           ATTR_FILE_ALLOCSIZE    (files)
  const CommonLen = 64

  iterator entries*(path: string, buf: pointer, status: var ListStatus): Entry =
    ## Yields every entry of `path`. `buf` must hold `BufSize` bytes.
    let fd = posix.open(path.cstring, O_RDONLY or O_DIRECTORY_MAC or O_NOFOLLOW_MAC or O_CLOEXEC_MAC)
    if fd < 0:
      status = statusFromErrno()
    else:
      status = lsOk
      var alist = AttrList(
        bitmapcount: ATTR_BIT_MAP_COUNT,
        commonattr: ATTR_CMN_RETURNED_ATTRS or ATTR_CMN_ERROR or ATTR_CMN_NAME or
                    ATTR_CMN_OBJTYPE or ATTR_CMN_MODTIME or ATTR_CMN_FILEID,
        dirattr: ATTR_DIR_MOUNTSTATUS,
        fileattr: ATTR_FILE_LINKCOUNT or ATTR_FILE_ALLOCSIZE)
      block reading:
        while true:
          let n = getattrlistbulk(fd, addr alist, buf, csize_t(BufSize), FSOPT_PACK_INVAL_ATTRS)
          if n == 0: break
          if n < 0:
            if errno == EINTR: continue
            status = statusFromErrno()
            break
          var off = 0
          for i in 0 ..< int(n):
            let rec = cast[pointer](cast[uint](buf) + uint(off))
            let recLen = int(rd32(rec, 0))
            if recLen < CommonLen or off + recLen > BufSize:
              status = lsFailed
              break reading
            off += recLen
            let common = rd32(rec, 4)
            if (common and ATTR_CMN_NAME) == 0: continue
            let nameOff = 28 + int(cast[int32](rd32(rec, 28)))
            var nameLen = int(rd32(rec, 32))
            if nameOff < CommonLen or nameOff + nameLen > recLen: continue
            let namePtr = cast[cstring](cast[uint](rec) + uint(nameOff))
            while nameLen > 0 and namePtr[nameLen - 1] == '\0': dec nameLen
            if nameLen == 0: continue
            var e = Entry(name: namePtr, nameLen: nameLen, kind: ekOther)
            let fileAttrs = rd32(rec, 16)
            case rd32(rec, 36)
            of VREG: e.kind = ekFile
            of VDIR:
              e.kind = ekDir
              if (rd32(rec, 12) and ATTR_DIR_MOUNTSTATUS) != 0 and nameOff >= 68:
                e.mount = (rd32(rec, 64) and DIR_MNTSTATUS_MNTPOINT) != 0
            of VLNK: e.kind = ekLink
            else: discard
            if (common and ATTR_CMN_MODTIME) != 0: e.mtime = cast[int64](rd64(rec, 40))
            if (common and ATTR_CMN_FILEID) != 0: e.fileId = rd64(rec, 56)
            const both = ATTR_FILE_LINKCOUNT or ATTR_FILE_ALLOCSIZE
            if e.kind != ekDir and (fileAttrs and both) == both and nameOff >= 76:
              e.links = rd32(rec, 64)
              e.alloc = cast[int64](rd64(rec, 68))
            yield e
      discard posix.close(fd)

elif defined(posix):
  proc dirfd(d: ptr DIR): cint {.importc, header: "<dirent.h>".}
  proc fstatat(fd: cint, path: cstring, st: var Stat, flags: cint): cint
    {.importc, header: "<sys/stat.h>".}
  var AT_SYMLINK_NOFOLLOW {.importc, header: "<fcntl.h>".}: cint

  iterator entries*(path: string, buf: pointer, status: var ListStatus): Entry =
    listedDirAlloc = 0
    let d = opendir(path.cstring)
    if d == nil:
      status = statusFromErrno()
    else:
      status = lsOk
      let dfd = dirfd(d)
      var rootSt: Stat
      if fstat(dfd, rootSt) == 0: listedDirAlloc = int64(rootSt.st_blocks) * 512
      while true:
        let ent = readdir(d)
        if ent == nil: break
        let namePtr = cast[cstring](addr ent.d_name)
        let nameLen = namePtr.len
        if nameLen == 0 or (namePtr[0] == '.' and (nameLen == 1 or
            (nameLen == 2 and namePtr[1] == '.'))): continue
        var st: Stat
        if fstatat(dfd, namePtr, st, AT_SYMLINK_NOFOLLOW) != 0: continue
        var e = Entry(name: namePtr, nameLen: nameLen, kind: ekOther,
                      alloc: int64(st.st_blocks) * 512, links: uint32(st.st_nlink),
                      fileId: uint64(st.st_ino), mtime: int64(st.st_mtim.tv_sec))
        if S_ISREG(st.st_mode): e.kind = ekFile
        elif S_ISDIR(st.st_mode):
          e.kind = ekDir
          e.alloc = 0
          e.mount = st.st_dev != rootSt.st_dev
        elif S_ISLNK(st.st_mode): e.kind = ekLink
        yield e
      discard closedir(d)

else:
  import std/[os, times, winlean]

  # FindFirstFileEx returns size, time and attributes with each name, so no
  # file is opened. Sizes are file lengths; hard links are not deduplicated.
  proc findFirstFileExW(name: WideCString, infoLevel: int32, data: var WIN32_FIND_DATA,
                        searchOp: int32, filter: pointer, flags: int32): Handle
    {.stdcall, dynlib: "kernel32", importc: "FindFirstFileExW".}

  const
    FindExInfoBasic = 1'i32
    FindFirstExLargeFetch = 2'i32
    AttrDirectory = 0x10'i32
    AttrReparsePoint = 0x400'i32
    TagSymlink = 0xA000000C'u32
    TagMountPoint = 0xA0000003'u32
    ErrFileNotFound = 2
    ErrPathNotFound = 3
    ErrAccessDenied = 5

  iterator entries*(path: string, buf: pointer, status: var ListStatus): Entry =
    listedDirAlloc = 0
    var pattern = path & "\\*"
    if pattern.len >= 248 and pattern.len > 2 and pattern[1] == ':':
      pattern = "\\\\?\\" & pattern
    var data: WIN32_FIND_DATA
    let h = findFirstFileExW(newWideCString(pattern), FindExInfoBasic, data, 0, nil,
                             FindFirstExLargeFetch)
    if h == Handle(-1):
      status = case int(osLastError())
        of ErrFileNotFound, ErrPathNotFound: lsMissing
        of ErrAccessDenied: lsDenied
        else: lsFailed
    else:
      status = lsOk
      while true:
        let name = $cast[WideCString](addr data.cFileName[0])
        if name != "." and name != "..":
          var e = Entry(name: name.cstring, nameLen: name.len, kind: ekFile, links: 1)
          let attrs = data.dwFileAttributes
          # The reparse tag sits in dwReserved0, right after nFileSizeLow.
          let tag = cast[ptr uint32](cast[uint](addr data.nFileSizeLow) + 4)[]
          if (attrs and AttrReparsePoint) != 0 and (tag == TagSymlink or tag == TagMountPoint):
            e.kind = ekLink
          elif (attrs and AttrDirectory) != 0:
            e.kind = ekDir
          else:
            e.alloc = (int64(cast[uint32](data.nFileSizeHigh)) shl 32) or
                      int64(cast[uint32](data.nFileSizeLow))
            let ticks = (int64(cast[uint32](data.ftLastWriteTime.dwHighDateTime)) shl 32) or
                        int64(cast[uint32](data.ftLastWriteTime.dwLowDateTime))
            e.mtime = ticks div 10_000_000 - 11_644_473_600
          yield e
        if findNextFileW(h, data) == 0: break
      findClose(h)

proc fileAlloc*(path: string, size: var int64, mtime: var int64): bool =
  ## Allocated size of a single file, for catalog locations that are files
  ## (disk images, swap files).
  when defined(posix):
    var st: Stat
    if lstat(path.cstring, st) != 0: return false
    size = int64(st.st_blocks) * 512
    mtime = int64(st.st_mtim.tv_sec)
    true
  else:
    try:
      let info = getFileInfo(path, followSymlink = false)
      size = info.size
      mtime = info.lastWriteTime.toUnix
      true
    except CatchableError: false
