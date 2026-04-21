/**
 * Claude Home Hub — Electron Main Process
 *
 * Wispr Flow integration: monitors global clipboard for voice commands.
 * Wispr handles speech-to-text (proven, reliable, already on user's PC).
 * We handle wake word detection, skill routing, and confirmation UI.
 *
 * Wake words: "Claude" (skill system) | "Maurice" (admin/focus)
 * Human-in-the-loop: confirmation banner before executing commands.
 */

const { app, BrowserWindow, Tray, Menu, ipcMain, nativeImage, clipboard } = require("electron");
const path = require("path");

// Set user data dir to avoid cache conflicts
app.setPath("userData", path.join(__dirname, ".electron-data"));

// ── SINGLE INSTANCE LOCK — prevent multiple windows ──────────
const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
  process.exit(0);
}
app.on("second-instance", () => {
  if (win) {
    if (win.isMinimized()) win.restore();
    win.show();
    win.focus();
  }
});

// Suppress GPU cache errors
app.commandLine.appendSwitch("disable-gpu-shader-disk-cache");
app.commandLine.appendSwitch("disable-gpu-program-cache");

// ── State ─────────────────────────────────────────────────────────
let win = null;
let tray = null;
const startTime = Date.now();

// ── Wake Word Patterns ────────────────────────────────────────────
const CLAUDE_RE = /\b(claude|cloud|clod|cord|clawed|cored|clyde|claw|clore|claud|clawd|klod|klawd|cloyd)\b/i;
const MAURICE_RE = /\b(maurice|morris|moris|morice|maris|mors|maurus)\b/i;
const PREFIX_RE = /(?:^|\b)(hey|hello|hi|ok|okay|yo)\s+/i;

// ── Clipboard Monitor ─────────────────────────────────────────────
let lastClipText = "";
let clipboardInterval = null;
let cooldownUntil = 0; // ignore clipboard changes until this timestamp

function startClipboardMonitor() {
  // Seed with current clipboard so we don't trigger on stale text
  lastClipText = clipboard.readText() || "";
  console.log("[CLIP] Clipboard monitor started (polling every 400ms)");

  clipboardInterval = setInterval(() => {
    if (!win || win.isDestroyed()) return;
    if (Date.now() < cooldownUntil) return; // in cooldown after processing

    const text = clipboard.readText();
    if (!text || text === lastClipText) return;
    if (text.length > 500) { lastClipText = text; return; } // ignore huge pastes

    lastClipText = text;
    const lower = text.trim().toLowerCase();

    // ── Check for Maurice (admin) ──
    if (MAURICE_RE.test(lower)) {
      console.log(`[CLIP] ADMIN WAKE detected: "${text.trim()}"`);
      cooldownUntil = Date.now() + 3000;
      win.show(); win.restore(); win.focus();
      win.webContents.send("admin-wake", { ts: Date.now() });
      win.webContents.send("clipboard-detected", {
        type: "admin",
        raw: text.trim(),
        command: ""
      });
      return;
    }

    // ── Check for Claude (primary) ──
    if (CLAUDE_RE.test(lower)) {
      // Extract the command part (everything after wake word)
      let cmd = lower
        .replace(PREFIX_RE, "")
        .replace(CLAUDE_RE, "")
        .replace(/^\s*[,.:;]?\s*/, "")
        .trim();

      console.log(`[CLIP] WAKE detected: "${text.trim()}" → command: "${cmd}"`);
      cooldownUntil = Date.now() + 3000;

      if (!win.isVisible()) win.show();
      win.focus();

      win.webContents.send("wake", { keyword: "claude", ts: Date.now() });

      // Send command for confirmation
      win.webContents.send("clipboard-command", {
        raw: text.trim(),
        command: cmd,
        ts: Date.now()
      });
      return;
    }

    // No wake word — ignore
  }, 400);
}

// ── Tray Icon ─────────────────────────────────────────────────────
function createTrayIcon() {
  const size = 16;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${size}" height="${size}" viewBox="0 0 16 16">
    <circle cx="8" cy="8" r="7" fill="#7c3aed"/>
    <rect x="6" y="3" width="4" height="6" rx="2" fill="#fff" opacity=".85"/>
    <path d="M5 8v1a3 3 0 0 0 6 0V8" stroke="#e5e7eb" stroke-width="1" fill="none" stroke-linecap="round"/>
    <line x1="8" y1="12" x2="8" y2="14" stroke="#e5e7eb" stroke-width="1" stroke-linecap="round"/>
  </svg>`;
  return nativeImage.createFromDataURL(
    "data:image/svg+xml;base64," + Buffer.from(svg).toString("base64")
  );
}

// ── Create Window ─────────────────────────────────────────────────
function createWindow() {
  win = new BrowserWindow({
    width: 1280,
    height: 900,
    minWidth: 900,
    minHeight: 600,
    title: "Claude Home Hub",
    icon: createTrayIcon(),
    backgroundColor: "#0d0d1a",
    webPreferences: {
      preload: path.join(__dirname, "preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false
    }
  });

  win.loadFile(path.join(__dirname, "renderer", "index.html"));

  // Minimize to tray instead of closing
  win.on("close", (e) => {
    if (!app.isQuitting) {
      e.preventDefault();
      win.hide();
    }
  });
}

// ── System Tray ───────────────────────────────────────────────────
function createTray() {
  tray = new Tray(createTrayIcon());
  tray.setToolTip('Claude Home Hub — Wispr Flow + Clipboard');

  const menu = Menu.buildFromTemplate([
    {
      label: "Show Claude Hub",
      click: () => { if (win) { win.show(); win.focus(); } }
    },
    { type: "separator" },
    {
      label: 'Wake: "Claude" → detected via clipboard',
      enabled: false
    },
    {
      label: 'Admin: "Maurice" → focus window',
      enabled: false
    },
    {
      label: "Engine: Wispr Flow → Clipboard monitor",
      enabled: false
    },
    { type: "separator" },
    {
      label: "Quit",
      click: () => { app.isQuitting = true; app.quit(); }
    }
  ]);
  tray.setContextMenu(menu);
  tray.on("double-click", () => { if (win) { win.show(); win.focus(); } });
}

// ── IPC Handlers ──────────────────────────────────────────────────
ipcMain.handle("get-status", () => ({
  listening: true,
  keyword: "claude",
  adminKeyword: "maurice",
  engine: "wispr-clipboard",
  uptime: Math.floor((Date.now() - startTime) / 1000)
}));

ipcMain.handle("get-keyword", () => "claude");

ipcMain.handle("manual-wake", () => {
  // Orb clicked — just trigger wake in renderer
  if (win && !win.isDestroyed()) {
    win.webContents.send("wake", { keyword: "claude", ts: Date.now() });
  }
});

// Renderer confirms execution of a command
ipcMain.handle("confirm-command", (_e, cmd) => {
  console.log(`[CLIP] Command confirmed: "${cmd}"`);
  if (win && !win.isDestroyed()) {
    win.webContents.send("command", { text: cmd });
  }
});

// Set cooldown (e.g. after speaking a response, the TTS output might get picked up)
ipcMain.handle("set-cooldown", (_e, ms) => {
  cooldownUntil = Date.now() + (ms || 3000);
});

// ── App Lifecycle ─────────────────────────────────────────────────
app.whenReady().then(() => {
  createWindow();
  createTray();

  win.webContents.on("did-finish-load", () => {
    win.webContents.send("init", {
      keyword: "claude",
      adminKeyword: "maurice",
      engine: "wispr-clipboard"
    });
  });

  // Start clipboard monitor
  startClipboardMonitor();
});

app.on("window-all-closed", () => {
  // Keep running in tray
});

app.on("activate", () => {
  if (win) { win.show(); win.focus(); }
});

// ── Graceful Shutdown ─────────────────────────────────────────────
app.on("before-quit", () => {
  console.log("[MAIN] Shutting down...");
  if (clipboardInterval) clearInterval(clipboardInterval);
});
