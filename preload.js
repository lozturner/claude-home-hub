/**
 * Claude Home Hub — Preload (IPC Bridge)
 *
 * Secure IPC channels between Electron main and renderer.
 * Wispr Flow clipboard integration: clipboard → main.js → IPC → renderer
 */

const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("claudeAPI", {
  // ── Events: main → renderer ──
  onInit:              (cb) => ipcRenderer.on("init",              (_, d) => cb(d)),
  onWake:              (cb) => ipcRenderer.on("wake",              (_, d) => cb(d)),
  onCommand:           (cb) => ipcRenderer.on("command",           (_, d) => cb(d)),
  onCommandTimeout:    (cb) => ipcRenderer.on("command-timeout",   (_, d) => cb(d)),
  onAdminWake:         (cb) => ipcRenderer.on("admin-wake",        (_, d) => cb(d)),
  onClipboardCommand:  (cb) => ipcRenderer.on("clipboard-command", (_, d) => cb(d)),
  onClipboardDetected: (cb) => ipcRenderer.on("clipboard-detected",(_, d) => cb(d)),

  // ── Commands: renderer → main ──
  manualWake:     ()     => ipcRenderer.invoke("manual-wake"),
  confirmCommand: (cmd)  => ipcRenderer.invoke("confirm-command", cmd),
  setCooldown:    (ms)   => ipcRenderer.invoke("set-cooldown", ms),
  getStatus:      ()     => ipcRenderer.invoke("get-status"),
  getKeyword:     ()     => ipcRenderer.invoke("get-keyword")
});
