## Runs the privileged helper to apply pending changes.
## Uses pkexec (polkit) when writing the real system as a normal user;
## runs the helper directly for a fake root (tests/sandbox) or when already root.

import std/[os, osproc, streams, strtabs, strutils, posix]
import ../core

const InstalledHelper* = "/usr/libexec/aptsourcesctl/aptsourcesctl_helper"

type
  HelperResult* = object
    ok*: bool
    cancelled*: bool ## user dismissed or was denied authentication
    message*: string
    backupDir*: string ## backup set of the previous files, "" if none were replaced

proc findHelper*(): string =
  ## Installed builds use the libexec helper (matches the polkit policy's
  ## exec.path); a development build uses the helper next to the executable.
  let local = getAppDir() / "aptsourcesctl_helper"
  if getAppDir() != "/usr/bin" and fileExists(local): local
  elif fileExists(InstalledHelper): InstalledHelper
  elif fileExists(local): local
  else: ""

proc runHelper*(paths: AptPaths, ops: openArray[WriteOp]): HelperResult =
  if ops.len == 0:
    return HelperResult(ok: true)
  let helper = findHelper()
  if helper.len == 0:
    return HelperResult(message: "Privileged helper not found (expected " &
      InstalledHelper & " or next to the application).")

  var cmd = helper
  var args: seq[string] = @[]
  var env: StringTableRef = nil # nil = inherit environment
  let fakeRoot = paths.root != "/"

  if fakeRoot:
    env = newStringTable(modeCaseSensitive)
    for k, v in envPairs(): env[k] = v
    env["APTSOURCESCTL_ROOT"] = absolutePath(paths.root)
  elif geteuid() != 0:
    cmd = findExe("pkexec")
    if cmd.len == 0:
      return HelperResult(message: "pkexec not found; install the 'pkexec' package " &
        "or run as root.")
    args = @[helper]

  var p: Process
  try:
    p = startProcess(cmd, args = args, env = env,
                     options = {poStdErrToStdOut, poUsePath})
  except OSError as e:
    return HelperResult(message: "Could not start " & cmd & ": " & e.msg)

  var output = ""
  var code = -1
  try:
    p.inputStream.write(toJson(ops))
    p.inputStream.close()
    output = p.outputStream.readAll()
    code = p.waitForExit()
  except CatchableError as e:
    output.add e.msg
  finally:
    p.close()

  # Split out the backup announcement from any error text.
  var backupDir = ""
  var rest: seq[string]
  for line in output.splitLines:
    if line.startsWith(BackupLinePrefix): backupDir = line[
        BackupLinePrefix.len .. ^1]
    elif line.len > 0: rest.add line
  output = rest.join("\n")

  if code == 0:
    return HelperResult(ok: true, backupDir: backupDir)
  if not fakeRoot and cmd != helper and code == 126:
    # pkexec: authentication dialog dismissed or not authorised
    return HelperResult(cancelled: true,
      message: "Authorisation was cancelled or denied; no changes were made.")
  if not fakeRoot and cmd != helper and code == 127:
    return HelperResult(message: "Authentication failed; no changes were made.\n" & output)
  HelperResult(backupDir: backupDir,
    message: (if output.len > 0: output else: "Helper exited with code " & $code))
