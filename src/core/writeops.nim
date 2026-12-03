## File operations sent from the GUI to the privileged helper, plus the
## validation and application logic the helper runs on them.
##
## The GUI never writes system files itself: it builds a list of `WriteOp`s,
## serialises them to JSON and pipes them to `aptsourcesctl_helper` (via
## pkexec when elevation is needed). The helper re-validates every path
## against a strict allow-list before touching anything.

import std/[json, os, strutils, times, sets, algorithm]
import ./paths

type
  WriteAction* = enum
    waWrite = "write"
    waDelete = "delete"

  WriteOp* = object
    action*: WriteAction
    path*: string     ## absolute path
    content*: string  ## file content for waWrite, ignored for waDelete

proc writeOp*(path, content: string): WriteOp =
  WriteOp(action: waWrite, path: path, content: content)

proc deleteOp*(path: string): WriteOp =
  WriteOp(action: waDelete, path: path)

proc toJson*(ops: openArray[WriteOp]): string =
  var arr = newJArray()
  for op in ops:
    var o = %*{"action": $op.action, "path": op.path}
    if op.action == waWrite:
      o["content"] = %op.content
    arr.add o
  $arr

proc parseWriteOps*(text: string): seq[WriteOp] =
  ## Parse the helper's JSON payload. Raises ValueError/JsonParsingError on bad input.
  let node = parseJson(text)
  if node.kind != JArray:
    raise newException(ValueError, "payload must be a JSON array")
  for item in node:
    if item.kind != JObject or not item.hasKey("action") or not item.hasKey("path"):
      raise newException(ValueError, "each operation needs 'action' and 'path'")
    let action = case item["action"].getStr()
      of "write": waWrite
      of "delete": waDelete
      else: raise newException(ValueError, "unknown action: " & item["action"].getStr())
    result.add WriteOp(
      action: action,
      path: item["path"].getStr(),
      content: if item.hasKey("content"): item["content"].getStr() else: "")

proc absolutePaths(p: AptPaths): AptPaths =
  AptPaths(root: normalizedPath(absolutePath(p.root)))

proc isAllowedTarget*(p: AptPaths, path: string): bool =
  ## True only for APT source and pinning files this program manages:
  ## sources.list, sources.list.d/*.{list,sources}, preferences, preferences.d/*.
  ## `path` must be absolute and already normalised (no "..", "//", trailing "/").
  if path.len == 0 or not path.isAbsolute: return false
  if normalizedPath(path) != path: return false
  let ap = p.absolutePaths
  if path == ap.sourcesList or path == ap.preferences: return true
  let (dir, name) = splitPath(path)
  if not name.isValidAptFileName or name.startsWith("."): return false
  if dir == ap.sourcesListD:
    return name.endsWith(".list") or name.endsWith(".sources")
  if dir == ap.preferencesD:
    return '.' notin name or name.endsWith(".pref")
  false

proc atomicWrite(path, content: string) =
  let (dir, name) = splitPath(path)
  if not dirExists(dir):
    createDir(dir)
  let tmp = dir / ("." & name & ".aptsourcesctl-tmp")
  try:
    writeFile(tmp, content)
    setFilePermissions(tmp, {fpUserRead, fpUserWrite, fpGroupRead, fpOthersRead})
    moveFile(tmp, path) # rename(2) within the same directory: atomic
  except CatchableError:
    try: removeFile(tmp) except CatchableError: discard
    raise

const MaxBackups* = 10  ## backup sets kept in backupRoot; older ones are pruned
const BackupLinePrefix* = "backup: "  ## helper stdout line announcing the backup set

type
  WriteResult* = object
    code*: int         ## 0 ok, 1 I/O failure (may be partial),
                       ## 2 path rejected / 3 backup failed (nothing changed)
    msg*: string
    backupDir*: string ## backup set created for this run, "" if nothing existed

proc isBackupSetName(name: string): bool =
  ## Names look like 2026-12-03T19-05-51 or 2026-12-03T19-05-51-2.
  name.len >= 19 and name[4] == '-' and name[10] == 'T' and
    name.allCharsInSet({'0'..'9', '-', 'T'})

proc newBackupSet(p: AptPaths): string =
  let base = p.backupRoot / now().format("yyyy-MM-dd'T'HH-mm-ss")
  result = base
  var n = 2
  while dirExists(result):
    result = base & "-" & $n
    inc n

proc backupFiles(p: AptPaths, ops: openArray[WriteOp]): string =
  ## Copy every existing file that is about to be overwritten or deleted into a
  ## new timestamped set, mirroring its path. Returns the set dir ("" if none).
  ## Raises on failure (caller must not apply anything then).
  let root = normalizedPath(absolutePath(p.root))
  var copied = initHashSet[string]()
  for op in ops:
    if op.path in copied or not fileExists(op.path): continue
    if result.len == 0:
      result = newBackupSet(p)
      createDir(result)
    let rel = relativePath(op.path, root)
    let dest = result / rel
    createDir(dest.parentDir)
    copyFileWithPermissions(op.path, dest)
    copied.incl op.path

proc pruneBackups*(p: AptPaths, keep = MaxBackups) =
  ## Delete the oldest backup sets beyond `keep`. Ignores unrelated entries.
  if not dirExists(p.backupRoot): return
  var sets: seq[string]
  for kind, path in walkDir(p.backupRoot):
    if kind == pcDir and path.extractFilename.isBackupSetName:
      sets.add path
  sets.sort()  # timestamp names sort chronologically
  for i in 0 ..< sets.len - keep:
    try: removeDir(sets[i]) except CatchableError: discard

proc applyWriteOps*(p: AptPaths, ops: openArray[WriteOp]): WriteResult =
  ## Validate every operation, back up the files they touch, then apply them in order.
  for op in ops:
    if not p.isAllowedTarget(op.path):
      return WriteResult(code: 2,
        msg: "Refusing to modify path outside managed APT files: " & op.path)
  try:
    result.backupDir = backupFiles(p, ops)
  except CatchableError as e:
    return WriteResult(code: 3,
      msg: "Could not back up files to " & p.backupRoot & ": " & e.msg &
           "\nNo changes were made.")
  for op in ops:
    try:
      case op.action
      of waDelete:
        if fileExists(op.path): removeFile(op.path)
      of waWrite:
        atomicWrite(op.path, op.content)
    except CatchableError as e:
      result.code = 1
      result.msg = "Failed to " & $op.action & " " & op.path & ": " & e.msg
      if result.backupDir.len > 0:
        result.msg.add "\nOriginal files are in " & result.backupDir
      return
  pruneBackups(p)
