// Optional MV3 companion extension for Chukki.
// Connects to the native messaging host `app.chukki.bridge` (Unix domain socket relay)
// and streams debounced tab/window snapshots with zero Accessibility tree overhead.
const HOST_NAME = "app.chukki.bridge";
let port = null;
let pushTimer = null;
let retryTimer = null;

function schedulePush() {
  if (pushTimer) clearTimeout(pushTimer);
  pushTimer = setTimeout(() => {
    pushTimer = null;
    sendSnapshot();
  }, 150);
}

async function sendSnapshot() {
  if (!port) return;
  try {
    const wins = await chrome.windows.getAll({ populate: true, windowTypes: ["normal", "popup", "app"] });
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
          favIconURL: t.favIconUrl || null,
        })),
      })),
    };
    port.postMessage(payload);
  } catch (_err) {
    // Transient errors while Chrome tears down a window are ignored; next event resyncs.
  }
}

async function handleCommand(msg) {
  if (!msg || typeof msg !== "object") return;
  const id = String(msg.id || "");
  try {
    switch (msg.type) {
      case "ping":
        port?.postMessage({ type: "ack", id, ok: true });
        return;
      case "activateTab": {
        const tabId = Number(msg.tabId);
        const tab = await chrome.tabs.update(tabId, { active: true });
        if (tab && typeof tab.windowId === "number") {
          await chrome.windows.update(tab.windowId, { focused: true });
        }
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "closeTab": {
        await chrome.tabs.remove(Number(msg.tabId));
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "toggleMute": {
        const tabId = Number(msg.tabId);
        const cur = await chrome.tabs.get(tabId);
        const muted = !(cur.mutedInfo && cur.mutedInfo.muted);
        await chrome.tabs.update(tabId, { muted });
        port?.postMessage({ type: "ack", id, ok: true });
        schedulePush();
        return;
      }
      case "newTab": {
        const opts = {};
        if (typeof msg.url === "string" && msg.url.length > 0) opts.url = msg.url;
        if (typeof msg.windowId === "number") opts.windowId = msg.windowId;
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
  try {
    port = chrome.runtime.connectNative(HOST_NAME);
    port.onMessage.addListener(handleCommand);
    port.onDisconnect.addListener(() => {
      port = null;
      if (retryTimer) clearTimeout(retryTimer);
      retryTimer = setTimeout(connect, 5000);
    });
    port.postMessage({ type: "hello", version: "1.0.0", browser: "chromium" });
    sendSnapshot();
  } catch (_err) {
    port = null;
    if (retryTimer) clearTimeout(retryTimer);
    retryTimer = setTimeout(connect, 5000);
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
