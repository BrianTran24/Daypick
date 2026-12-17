const { contextBridge, ipcRenderer } = require('electron')
contextBridge.exposeInMainWorld('daypick', {
  run: (type, params) => ipcRenderer.invoke('daypick', type, params),
})
