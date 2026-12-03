import std/[unittest, os, strutils]
import ../src/core
import ../src/gui/[appstate, privileged]

proc freshRoot(name: string): string =
  ## Copy the fixture tree to a scratch dir so tests can write to it.
  result = getTempDir() / ("aptsourcesctl-" & name & "-" & $getCurrentProcessId())
  removeDir(result)
  copyDir("tests/fixtures/root", result)

suite "write operations":
  let p = initAptPaths("/")

  test "allow-list accepts managed files only":
    check p.isAllowedTarget("/etc/apt/sources.list")
    check p.isAllowedTarget("/etc/apt/preferences")
    check p.isAllowedTarget("/etc/apt/sources.list.d/debian.sources")
    check p.isAllowedTarget("/etc/apt/sources.list.d/extra.list")
    check p.isAllowedTarget("/etc/apt/preferences.d/pins")
    check p.isAllowedTarget("/etc/apt/preferences.d/backports.pref")

    check not p.isAllowedTarget("/etc/aptX/sources.list")
    check not p.isAllowedTarget("/etc/apt/apt.conf.d/99evil")
    check not p.isAllowedTarget("/etc/apt/sources.list.d/../../shadow")
    check not p.isAllowedTarget("/etc/apt/sources.list.d/x.conf")
    check not p.isAllowedTarget("/etc/apt/sources.list.d/.hidden.list")
    check not p.isAllowedTarget("/etc/apt/sources.list.d/sub/x.list")
    check not p.isAllowedTarget("etc/apt/sources.list")
    check not p.isAllowedTarget("")

  test "json round trip":
    let ops = @[writeOp("/etc/apt/sources.list", "deb x y z\n\"q\"\n"),
                deleteOp("/etc/apt/sources.list.d/old.list")]
    let back = parseWriteOps(toJson(ops))
    check back == ops

  test "bad payload rejected":
    expect CatchableError: discard parseWriteOps("{}")
    expect CatchableError: discard parseWriteOps("""[{"action":"chmod","path":"/x"}]""")

  test "rejection leaves files untouched":
    let root = freshRoot("reject")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    let good = rp.sourcesList
    let before = readFile(good)
    let res = applyWriteOps(rp, @[writeOp(good, "changed\n"),
                                  writeOp(root / "etc/passwd", "x")])
    check res.code == 2
    check readFile(good) == before
    check not dirExists(rp.backupRoot)

suite "backups":
  test "previous versions are copied before writing and deleting":
    let root = freshRoot("backup")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    let list = rp.sourcesList
    let deb = rp.sourcesListD / "debian.sources"
    let listBefore = readFile(list)
    let debBefore = readFile(deb)
    let res = applyWriteOps(rp, @[writeOp(list, "changed\n"), deleteOp(deb),
                                  writeOp(rp.sourcesListD / "new.sources", "x\n")])
    check res.code == 0
    check res.backupDir.startsWith(rp.backupRoot)
    check readFile(res.backupDir / "etc/apt/sources.list") == listBefore
    check readFile(res.backupDir / "etc/apt/sources.list.d/debian.sources") == debBefore
    check not fileExists(res.backupDir / "etc/apt/sources.list.d/new.sources")
    check readFile(list) == "changed\n"
    check not fileExists(deb)

  test "no backup set when only new files are created":
    let root = freshRoot("nobackup")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    let res = applyWriteOps(rp, @[writeOp(rp.sourcesListD / "new.sources", "x\n")])
    check res.code == 0
    check res.backupDir == ""

  test "backup failure changes nothing":
    let root = freshRoot("backupfail")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    createDir(rp.backupRoot.parentDir)
    writeFile(rp.backupRoot, "not a directory")
    let before = readFile(rp.sourcesList)
    let res = applyWriteOps(rp, @[writeOp(rp.sourcesList, "changed\n")])
    check res.code == 3
    check readFile(rp.sourcesList) == before

  test "only the newest sets are kept":
    let root = freshRoot("prune")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    for i in 1 .. 12:
      createDir(rp.backupRoot / ("2020-01-" & align($i, 2, '0') & "T00-00-00"))
    createDir(rp.backupRoot / "keep-me")
    pruneBackups(rp)
    var names: seq[string]
    for kind, path in walkDir(rp.backupRoot): names.add path.extractFilename
    check names.len == MaxBackups + 1
    check "keep-me" in names
    check "2020-01-01T00-00-00" notin names
    check "2020-01-02T00-00-00" notin names
    check "2020-01-12T00-00-00" in names

  test "consecutive runs in the same second get distinct sets":
    let root = freshRoot("samesec")
    defer: removeDir(root)
    let rp = initAptPaths(root)
    let a = applyWriteOps(rp, @[writeOp(rp.sourcesList, "one\n")])
    let b = applyWriteOps(rp, @[writeOp(rp.sourcesList, "two\n")])
    check a.backupDir.len > 0 and b.backupDir.len > 0
    check a.backupDir != b.backupDir
    check readFile(b.backupDir / "etc/apt/sources.list") == "one\n"

suite "apply through helper":
  test "pending changes are written by the helper (fake root)":
    let root = freshRoot("apply")
    defer: removeDir(root)
    let state = newAppState(root)
    var olIdx = -1
    for i, s in state.sources:
      if s.format == sfOneLine: olIdx = i
    check olIdx >= 0
    let origPath = state.sources[olIdx].path
    check state.convertFileToDeb822(olIdx)

    let ops = state.pendingOps()
    check ops.len == 2
    for op in ops: check op.path.isAbsolute

    if findHelper().len == 0:
      # helper binary not built next to the test executable; apply in-process
      check applyWriteOps(state.paths, ops).code == 0
    else:
      let res = runHelper(state.paths, ops)
      check res.ok
      check res.backupDir.len > 0 and dirExists(res.backupDir)
      check fileExists(res.backupDir / "etc/apt/sources.list")
    check not fileExists(origPath)
    check fileExists(state.paths.sourcesListD / "sources.sources")

    state.reload()
    check not state.isDirty()

