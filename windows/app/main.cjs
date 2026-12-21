'use strict'
const { app, BrowserWindow, ipcMain, dialog, shell, safeStorage, session } = require('electron')
const fs = require('node:fs')
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const { Service } = require('./service.cjs')
const { seal } = require('./sync.cjs')
const { check, validate } = require('./model.cjs')
const { clientId } = require('./config.json')
const entry = pathToFileURL(path.join(__dirname, 'index.html')).href
let win
if (!app.requestSingleInstanceLock()) app.quit()
else {
  app.on('second-instance', () => {
    if (win) {
      if (win.isMinimized()) win.restore()
      win.focus()
    }
  })
  app.on('window-all-closed', () => app.quit())
  app
    .whenReady()
    .then(start)
    .catch(() => {
      dialog.showErrorBox(
        'Daypick',
        'Unable to unlock or read the local workspace. Sign in as the original Windows user and check disk permissions. The original file was kept.',
      )
      app.quit()
    })
}
function start() {
  check(safeStorage.isEncryptionAvailable())
  const file = path.join(app.getPath('userData'), 'workspace.dat')
  const data = fs.existsSync(file) ? JSON.parse(safeStorage.decryptString(fs.readFileSync(file))) : null
  if (data) validate(data.lines)
  function save(state) {
    const bytes = safeStorage.encryptString(JSON.stringify(state))
    const tmp = file + '.tmp'
    try {
      fs.writeFileSync(tmp, bytes, { flush: true })
      fs.renameSync(tmp, file)
    } catch {
      throw Error('Save failed. Check disk space and write permissions.')
    }
  }
  const service = new Service(data, save, clientId)
  if (!data) save(service.state)
  app.setAppUserModelId('app.daypick.windows')
  session.defaultSession.setPermissionRequestHandler((_wc, _permission, reply) => reply(false))
  session.defaultSession.setPermissionCheckHandler(() => false)
  win = new BrowserWindow({
    width: 1320,
    height: 850,
    minWidth: 1010,
    minHeight: 670,
    title: 'Daypick',
    autoHideMenuBar: true,
    backgroundColor: '#f7f7f8',
    icon: path.join(__dirname, 'icon.png'),
    show: false,
    webPreferences: {
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true,
      webviewTag: false,
      preload: path.join(__dirname, 'preload.cjs'),
    },
  })
  win.removeMenu()
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', (e) => e.preventDefault())
  win.webContents.on('will-attach-webview', (e) => e.preventDefault())
  ipcMain.handle('daypick', async (event, type, p = {}) => {
    try {
      check(
        event.sender === win.webContents &&
          event.senderFrame === win.webContents.mainFrame &&
          event.senderFrame.url === entry,
      )
      if (type === 'openDevice') {
        await shell.openExternal('https://github.com/login/device')
        return {}
      }
      if (type === 'backup') {
        const bytes = await seal(service.state.lines, p.pass)
        const target = await dialog.showSaveDialog(win, {
          defaultPath: 'Daypick-' + new Date().toISOString().slice(0, 10) + '.enc',
          filters: [{ name: 'Daypick Encrypted Backup', extensions: ['enc'] }],
        })
        if (target.canceled) return { canceled: true }
        fs.writeFileSync(target.filePath, bytes, { flush: true })
        return {}
      }
      if (type === 'import') {
        const src = await dialog.showOpenDialog(win, {
          properties: ['openFile'],
          filters: [{ name: 'Daypick Encrypted Backup', extensions: ['enc'] }],
        })
        if (src.canceled) return { canceled: true }
        check(fs.statSync(src.filePaths[0]).size <= 33554432, 'The backup exceeds 32 MB.')
        return await service.run(type, { pass: p.pass, bytes: fs.readFileSync(src.filePaths[0]) })
      }
      return await service.run(type, p)
    } catch (e) {
      return {
        error:
          e.message && /^[\u3400-\u9fff]/.test(e.message)
            ? e.message
            : 'The action wasn’t completed. Check the data format and your network, then try again.',
      }
    }
  })
  win.once('ready-to-show', () => win.show())
  win.loadURL(entry)
}
