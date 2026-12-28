// Optional MV3 companion extension for Chukki.
// Connects to the native messaging host `app.chukki.bridge` (Unix domain socket relay)
// and streams debounced tab/window snapshots with zero Accessibility tree overhead.
const HOST_NAME = "app.chukki.bridge";
let port = null;
let pushTimer = null;
let retryTimer = null;
let retryMs = 5000; // doubles while Chukki is closed, to 25 s: each try starts a process, and Chrome stops an idle worker at 30 s
let lastConnectAttempt = 0;

function schedulePush() {
  if (!port) connect();
  if (pushTimer) clearTimeout(pushTimer);
  pushTimer = setTimeout(() => {
    pushTimer = null;
    sendSnapshot();
  }, 150);
}

const MAX_FAVICON_DATA_CHARS = 4096;

function safeFavIconURL(url) {
  if (typeof url !== "string" || url.length === 0) return null;
  if (url.startsWith("data:") && url.length > MAX_FAVICON_DATA_CHARS) return null;
  return url;
}

function parseTabId(raw) {
  if (typeof raw !== "number" && (typeof raw !== "string" || !/^\d+$/.test(raw))) return null;
  const n = Number(raw);
  return Number.isSafeInteger(n) && n >= 0 ? n : null;
}

function parseWebURL(raw) {
  if (typeof raw !== "string" || raw.length === 0) return null;
  try {
    const parsed = new URL(raw);
    return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.href : null;
  } catch (_err) {
    return null;
  }
}

async function sendSnapshot() {
  const activePort = port;
  if (!activePort) {
    connect();
    return;
  }
  try {
    const wins = await chrome.windows.getAll({ populate: true, windowTypes: ["normal", "popup", "app"] });
    // Guard against disconnect or reconnect completing while windows.getAll was in flight.
    if (port !== activePort) return;
    const payload = {
      type: "snapshot",
      windows: wins.map((w) => ({
        id: w.id,
        focused: Boolean(w.focused),
        title: (w.tabs && w.tabs.find((t) => t.active)?.title) || "",
        tabs: (w.tabs || []).map((t, idx) => ({
          id: String(t.id),
          index: typeof t.index === "number" ? t.index : idx,
          title: t.title || "",
          url: t.url || "",
          active: Boolean(t.active),
          audible: Boolean(t.audible),
          muted: Boolean(t.mutedInfo && t.mutedInfo.muted),
          favIconURL: safeFavIconURL(t.favIconUrl),
        })),
      })),
    };
    activePort.postMessage(payload);
  } catch (_err) {
    // Transient errors while Chrome tears down a window are ignored; next event resyncs.
  }
}

async function handleCommand(msg) {
  retryMs = 5000;
  if (!msg || typeof msg !== "object") return;
  const id = String(msg.id || "");
  try {
    switch (msg.type) {
      case "ping":
        port?.postMessage({ type: "ack", id, ok: true });
        return;
      case "activateTab": {
        const tabId = parseTabId(msg.tabId);
        if (tabId === null) {
          port?.postMessage({ type: "ack", id, ok: false, error: "invalid_tab_id" });
          return;
        }
        const tab = await chrome.tabs.update(tabId, { active: true });
        if (tab && typeof tab.windowId === "number") {
          await chrome.windows.update(tab.windowId, { focused: true });
        }
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "closeTab": {
        const tabId = parseTabId(msg.tabId);
        if (tabId === null) {
          port?.postMessage({ type: "ack", id, ok: false, error: "invalid_tab_id" });
          return;
        }
        await chrome.tabs.remove(tabId);
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "discardTab": {
        const tabId = parseTabId(msg.tabId);
        if (tabId === null) {
          port?.postMessage({ type: "ack", id, ok: false, error: "invalid_tab_id" });
          return;
        }
        const discarded = await chrome.tabs.discard(tabId);
        port?.postMessage({ type: "ack", id, ok: Boolean(discarded) });
        schedulePush();
        return;
      }
      case "toggleMute": {
        const tabId = parseTabId(msg.tabId);
        if (tabId === null) {
          port?.postMessage({ type: "ack", id, ok: false, error: "invalid_tab_id" });
          return;
        }
        const cur = await chrome.tabs.get(tabId);
        const muted = !(cur.mutedInfo && cur.mutedInfo.muted);
        await chrome.tabs.update(tabId, { muted });
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "newTab": {
        const opts = {};
        if (msg.url !== undefined && msg.url !== null && msg.url !== "") {
          const safe = parseWebURL(msg.url);
          if (!safe) {
            port?.postMessage({ type: "ack", id, ok: false, error: "invalid_url" });
            return;
          }
          opts.url = safe;
        }
        if (msg.windowId !== undefined && msg.windowId !== null) {
          if (!Number.isSafeInteger(msg.windowId) || msg.windowId < 0) {
            port?.postMessage({ type: "ack", id, ok: false, error: "invalid_window_id" });
            return;
          }
          opts.windowId = msg.windowId;
        }
        await chrome.tabs.create(opts);
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      default:
        port?.postMessage({ type: "ack", id, ok: false, error: "unknown_command" });
    }
  } catch (err) {
    port?.postMessage({ type: "ack", id, ok: false, error: String(err) });
  }
}

function connect() {
  if (port) return;
  const now = Date.now();
  if (now - lastConnectAttempt < 1000) return;
  lastConnectAttempt = now;
  if (retryTimer) {
    clearTimeout(retryTimer);
    retryTimer = null;
  }
  try {
    port = chrome.runtime.connectNative(HOST_NAME);
    port.onMessage.addListener(handleCommand);
    port.onDisconnect.addListener(() => {
      void chrome.runtime.lastError;
      port = null;
      if (pushTimer) {
        clearTimeout(pushTimer);
        pushTimer = null;
      }
      if (retryTimer) clearTimeout(retryTimer);
      retryTimer = setTimeout(connect, retryMs);
      retryMs = Math.min(retryMs * 2, 25000);
    });
    port.postMessage({ type: "hello", version: "1.0.0", browser: "chromium" });
    sendSnapshot();
  } catch (_err) {
    port = null;
    if (retryTimer) clearTimeout(retryTimer);
    retryTimer = setTimeout(connect, retryMs);
    retryMs = Math.min(retryMs * 2, 25000);
  }
}

chrome.tabs.onCreated.addListener(schedulePush);
chrome.tabs.onRemoved.addListener(schedulePush);
chrome.tabs.onActivated.addListener(schedulePush);
chrome.tabs.onUpdated.addListener((_id, info) => {
  if (info.title !== undefined || info.url !== undefined || info.audible !== undefined || info.mutedInfo !== undefined) {
    schedulePush();
  }
});
chrome.windows.onFocusChanged.addListener(schedulePush);
chrome.windows.onCreated.addListener(schedulePush);
chrome.windows.onRemoved.addListener(schedulePush);

connect();
