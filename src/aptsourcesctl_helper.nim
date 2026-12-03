## Privileged helper for AptSourcesCtl.
## Run via pkexec: reads a JSON list of write/delete operations on stdin,
## validates every path against the managed APT files, then applies them
## atomically (temp file + rename). Existing files are first copied to a
## timestamped set under /var/backups/aptsourcesctl (newest 10 kept).
##
## Exit codes: 0 ok, 1 error (I/O or bad input), 2 path rejected,
## 3 backup failed (nothing changed for 2 and 3).

import std/[os, strutils]
import ./core/[paths, writeops]

proc main() =
  if paramCount() >= 1 and paramStr(1) in ["--help", "-h"]:
    echo "AptSourcesCtl privileged helper - expects a JSON list of operations on stdin"
    quit(0)

  # A fake root is only honoured for unprivileged test/sandbox runs. Under
  # pkexec (which also scrubs the environment) always operate on the real system.
  let root =
    if getEnv("PKEXEC_UID").len > 0: "/"
    else: getEnv("APTSOURCESCTL_ROOT", "/")

  let input = stdin.readAll()
  if input.strip.len == 0:
    quit(0)

  var ops: seq[WriteOp]
  try:
    ops = parseWriteOps(input)
  except CatchableError as e:
    stderr.writeLine("Helper error: invalid payload: " & e.msg)
    quit(1)

  let res = applyWriteOps(initAptPaths(root), ops)
  if res.backupDir.len > 0:
    stdout.writeLine(BackupLinePrefix & res.backupDir)
    stdout.flushFile()
  if res.msg.len > 0:
    stderr.writeLine(res.msg)
  quit(res.code)

when isMainModule:
  main()
