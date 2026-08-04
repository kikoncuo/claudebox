// Automatic clipboard sync for noVNC.
// noVNC 1.7 only ships a manual clipboard textarea; this bridges it to the
// browser's real clipboard in both directions. Text only - the RFB protocol
// has no concept of image clipboard data.
export function installClipboardSync(UI) {
  let lastSeen = '';        // last value we know both sides agree on
  let rfbBound = null;

  async function toLocal(text) {
    if (typeof text !== 'string' || text === lastSeen) return;
    lastSeen = text;
    try { await navigator.clipboard.writeText(text); } catch (e) { /* needs focus/permission */ }
  }

  async function toRemote() {
    if (!document.hasFocus() || !rfbBound) return;
    let text;
    try { text = await navigator.clipboard.readText(); } catch (e) { return; }
    if (typeof text !== 'string' || text === '' || text === lastSeen) return;
    lastSeen = text;
    try { rfbBound.clipboardPasteFrom(text); } catch (e) { /* not connected yet */ }
  }

  // UI.rfb only exists once connected, so watch for it.
  function bind() {
    if (UI.rfb && UI.rfb !== rfbBound) {
      rfbBound = UI.rfb;
      rfbBound.addEventListener('clipboard', (e) => toLocal(e.detail && e.detail.text));
    }
  }

  setInterval(bind, 1000);
  setInterval(toRemote, 1000);
  addEventListener('focus', toRemote);
  bind();
}
