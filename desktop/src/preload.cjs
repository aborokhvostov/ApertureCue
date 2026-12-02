const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('aperture', {
  request: (action, values) => ipcRenderer.invoke('desktop:request', action, values),
  onState: listener => ipcRenderer.on('desktop:state', (_event, state) => listener(state))
});
