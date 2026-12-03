## Main window for AptSourcesCtl in native system configuration panel style.

import seaqt/[qmainwindow, qwidget, qvboxlayout, qhboxlayout, qlistwidget,
              qstackedwidget, qpushbutton, qmessagebox]
import ./appstate
import ../core/[paths, writeops]
import ./widgets/statusbar
import ./diffdialog
import ./sourcesview
import ./keyringsview
import ./pinningview
import ./diagnosticsview
import ./privileged

type
  MainWindow* = ref object
    win*: QMainWindow
    state*: AppState
    sidebar*: QListWidget
    stack*: QStackedWidget
    footer*: ActionFooter
    sourcesView*: SourcesView
    keyringsView*: KeyringsView
    pinningView*: PinningView
    diagView*: DiagnosticsView

proc applyPendingChanges*(self: MainWindow)

proc createMainWindow*(state: AppState): MainWindow =
  var win = QMainWindow.create()
  win.setWindowTitle("Software Sources & Repositories - APT Configuration")
  win.resize(1000, 680)

  var central = QWidget.create()
  var rootLayout = QVBoxLayout.create(central)
  rootLayout.owned = false

  # Content area with Sidebar on left and StackedWidget on right
  var contentLayout = QHBoxLayout.create()
  contentLayout.owned = false

  var sidebar = QListWidget.create()
  sidebar.owned = false
  sidebar.setMaximumWidth(210)

  sidebar.addItem("Repositories")
  sidebar.addItem("Signing Keys")
  sidebar.addItem("Package Pinning")
  sidebar.addItem("Diagnostics")
  sidebar.setCurrentRow(0)
  contentLayout.addWidget(sidebar)

  # Stack
  var stack = QStackedWidget.create()
  var sv = createSourcesView(stack, state)
  var kv = createKeyringsView(stack, state)
  var pv = createPinningView(stack, state)
  var dv = createDiagnosticsView(stack, state)

  discard stack.addWidget(sv.widget)
  discard stack.addWidget(kv.widget)
  discard stack.addWidget(pv.widget)
  discard stack.addWidget(dv.widget)
  contentLayout.addWidget(stack, 1)

  rootLayout.addLayout(contentLayout, 1)

  # Footer
  var footer = createActionFooter(central, state)
  rootLayout.addWidget(footer.widget)

  win.setCentralWidget(central)
  central.owned = false
  sidebar.owned = false
  stack.owned = false
  win.owned = false
  let winH = win.h
  let stackH = stack.h

  result = MainWindow(
    win: win,
    state: state,
    sidebar: sidebar,
    stack: stack,
    footer: footer,
    sourcesView: sv,
    keyringsView: kv,
    pinningView: pv,
    diagView: dv
  )
  result.win.owned = true

  let mw = result

  # Wire navigation
  mw.sidebar.onCurrentRowChanged(proc(row: cint) {.raises: [].} =
    try:
      var s = QStackedWidget(h: stackH, owned: false)
      s.setCurrentIndex(row)
    except Exception: discard
  )

  # Wire state change notifications
  state.addChangeListener(proc() =
    mw.footer.updateState()
    mw.sourcesView.populate()
    mw.keyringsView.populate()
    mw.pinningView.populate()
    mw.diagView.populate()
  )

  # Wire footer buttons
  mw.footer.revertBtn.onClicked(proc() {.raises: [].} =
    try:
      var w = QWidget(h: winH, owned: false)
      let reply = QMessageBox.question(w, "Revert Changes",
        "Discard all unsaved modifications and revert to files on disk?",
        "Revert", "Cancel")
      if reply == 0:
        mw.state.revertAll()
    except Exception: discard
  )

  mw.footer.diffBtn.onClicked(proc() {.raises: [].} =
    try:
      var w = QWidget(h: winH, owned: false)
      showDiffDialog(w, mw.state)
    except Exception: discard
  )

  mw.footer.reloadBtn.onClicked(proc() {.raises: [].} =
    try: mw.state.reload() except Exception: discard
  )

  mw.footer.applyBtn.onClicked(proc() {.raises: [].} =
    try: mw.applyPendingChanges() except Exception: discard
  )

proc applyPendingChanges*(self: MainWindow) =
  let diffs = self.state.getDiffs()
  if diffs.len == 0: return

  var w = QWidget(h: self.win.h, owned: false)
  let backupRoot = self.state.paths.backupRoot
  let reply = QMessageBox.question(w, "Apply Changes",
    "Are you sure you want to commit " & $diffs.len &
    " file change(s) to the system?\n\n" &
    "The current versions of affected files will first be backed up to " &
    backupRoot & " (the " & $MaxBackups & " most recent backups are kept).",
    "Apply", "Cancel")
  if reply != 0: return

  let res = runHelper(self.state.paths, self.state.pendingOps())
  if res.ok:
    var msg = "Successfully applied all modifications to APT configuration."
    if res.backupDir.len > 0:
      msg.add "\n\nPrevious versions were saved to:\n" & res.backupDir &
        "\n\nBackups are kept even if AptSourcesCtl is uninstalled; " &
        "delete " & backupRoot & " manually if no longer needed."
    discard QMessageBox.information(w, "Changes Applied", msg)
    self.state.reload()
  elif res.cancelled:
    discard QMessageBox.information(w, "Changes Not Applied", res.message)
  else:
    discard QMessageBox.critical(w, "Error Applying Changes",
      "The changes could not be applied:\n\n" & res.message)
