# Chukki Bridge (Optional Extension)

Optional Manifest V3 Chrome extension that streams open tabs, URLs, and audible state to Chukki over a local owner-only Unix socket (`~/Library/Application Support/Chukki/bridge.sock`), avoiding macOS Accessibility tree walks.

Without it, Chukki continues to work normally using Accessibility and MediaRemote.

## Setup (3 steps)

1. Open **Chukki → Settings → Canvas** and enable **Browser extension bridge**.
2. Click **Install Native Host** (writes `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/app.chukki.bridge.json`).
3. In Chrome, open `chrome://extensions`, enable **Developer mode**, click **Load unpacked**, and select this `extension/` folder. Update `allowed_origins` in the manifest if your unpacked extension ID differs.
