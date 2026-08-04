#!/usr/bin/env node
// claudebox hub: identity + presence + uploads.
// Access control is the tailnet; these accounts exist so people can tell each
// other apart and see who is on which tab. Mounted at /api and /paste.
const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const PORT = 8090;
const DIR = '/opt/claudebox';
const USERS_FILE = path.join(DIR, 'users.json');
const SECRET_FILE = path.join(DIR, 'secret');
const UPLOAD_DIR = '/srv/claudebox/uploads';
const SESSION_DAYS = 60;
const PRESENCE_TTL = 25_000;

fs.mkdirSync(UPLOAD_DIR, { recursive: true });
if (!fs.existsSync(SECRET_FILE)) {
  fs.writeFileSync(SECRET_FILE, crypto.randomBytes(32).toString('hex'), { mode: 0o600 });
}
const SECRET = fs.readFileSync(SECRET_FILE, 'utf8').trim();
const PALETTE = ['#c96442', '#4a7c8a', '#7d6a9c', '#5f8a5f', '#b08a3e', '#a05a7a', '#3f7f79', '#8a5f4a'];

/* ---------------------------------------------------------------- users */

const loadUsers = () => { try { return JSON.parse(fs.readFileSync(USERS_FILE, 'utf8')); } catch { return {}; } };
const saveUsers = (u) => fs.writeFileSync(USERS_FILE, JSON.stringify(u, null, 2), { mode: 0o600 });
const hash = (pw, salt) => crypto.scryptSync(pw, salt, 64).toString('hex');
const publicUser = (u) => ({ id: u.id, username: u.username, name: u.name, icon: u.icon, color: u.color });

function createUser(username, password) {
  const users = loadUsers();
  const id = String(username).toLowerCase();
  if (!/^[a-zA-Z0-9_.-]{2,24}$/.test(username)) return { error: 'Username: 2-24 characters, letters/numbers/._- only.' };
  if (users[id]) return { error: 'That username is taken.' };
  if (String(password).length < 8) return { error: 'Password must be at least 8 characters.' };
  const salt = crypto.randomBytes(16).toString('hex');
  users[id] = {
    id, username, salt, hash: hash(password, salt),
    name: username, icon: '🙂',
    color: PALETTE[Object.keys(users).length % PALETTE.length],
    created: Date.now(),
  };
  saveUsers(users);
  return { user: users[id] };
}

function checkUser(username, password) {
  const u = loadUsers()[String(username).toLowerCase()];
  if (!u) return null;
  const a = Buffer.from(hash(password, u.salt));
  const b = Buffer.from(u.hash);
  return a.length === b.length && crypto.timingSafeEqual(a, b) ? u : null;
}

/* ------------------------------------------------------------- sessions */

const sign = (d) => crypto.createHmac('sha256', SECRET).update(d).digest('base64url');
function makeToken(id) {
  const p = Buffer.from(JSON.stringify({ id, exp: Date.now() + SESSION_DAYS * 864e5 })).toString('base64url');
  return `${p}.${sign(p)}`;
}
function readToken(tok) {
  if (!tok || !tok.includes('.')) return null;
  const [p, s] = tok.split('.');
  const want = Buffer.from(sign(p));
  const got = Buffer.from(s);
  if (want.length !== got.length || !crypto.timingSafeEqual(want, got)) return null;
  try {
    const { id, exp } = JSON.parse(Buffer.from(p, 'base64url').toString());
    return Date.now() > exp ? null : (loadUsers()[id] || null);
  } catch { return null; }
}
function cookies(req) {
  return Object.fromEntries(String(req.headers.cookie || '').split(';').filter(Boolean).map((c) => {
    const i = c.indexOf('=');
    return i < 0 ? [c.trim(), ''] : [c.slice(0, i).trim(), decodeURIComponent(c.slice(i + 1).trim())];
  }));
}
const userFor = (req) => readToken(cookies(req).cbsid);

/* ------------------------------------------------------------- presence */

const presence = new Map();
const streams = new Set();

function roster() {
  const now = Date.now();
  for (const [id, e] of presence) if (now - e.ts > PRESENCE_TTL) presence.delete(id);
  return [...presence.values()].map((e) => ({ ...publicUser(e.user), tab: e.tab }));
}
function broadcast() {
  const line = `data: ${JSON.stringify({ users: roster() })}\n\n`;
  for (const res of streams) { try { res.write(line); } catch {} }
}
setInterval(() => {
  const n = presence.size;
  roster();
  if (presence.size !== n) broadcast();
}, 8000).unref();

/* ---------------------------------------------------------------- utils */

const EXT = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', svg: 'image/svg+xml', avif: 'image/avif' };

function json(res, code, obj) {
  res.writeHead(code, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(obj));
}
function body(req, limit, cb) {
  const chunks = [];
  let size = 0;
  req.on('data', (c) => { size += c.length; if (size > limit) req.destroy(); else chunks.push(c); });
  req.on('end', () => cb(Buffer.concat(chunks)));
}
const readJson = (req, cb) => body(req, 65536, (b) => { try { cb(JSON.parse(b.toString() || '{}')); } catch { cb(null); } });
function stamp() {
  const d = new Date();
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}
function safeUpload(name) {
  if (!name || name.includes('/') || name.includes('\\') || name.startsWith('.')) return null;
  const full = path.resolve(UPLOAD_DIR, name);
  return full.startsWith(UPLOAD_DIR + path.sep) ? full : null;
}

/* --------------------------------------------------------------- routes */

http.createServer((req, res) => {
  // `tailscale serve --set-path` strips the mount prefix before forwarding,
  // so paths arrive here already relative (/api/me -> /me, /paste/ -> /).
  const url = req.url.split('?')[0] || '/';
  const me = userFor(req);

  if (req.method === 'POST' && (url === '/login' || url === '/signup')) {
    return readJson(req, (b) => {
      if (!b || !b.username || !b.password) return json(res, 400, { error: 'Username and password required.' });
      let user;
      if (url === '/signup') {
        const r = createUser(String(b.username).trim(), b.password);
        if (r.error) return json(res, 400, { error: r.error });
        user = r.user;
      } else {
        user = checkUser(String(b.username).trim(), b.password);
        if (!user) return json(res, 401, { error: 'Wrong username or password.' });
      }
      res.setHeader('Set-Cookie',
        `cbsid=${makeToken(user.id)}; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=${SESSION_DAYS * 86400}`);
      return json(res, 200, { user: publicUser(user) });
    });
  }

  if (url === '/me') {
    return me ? json(res, 200, { user: publicUser(me) }) : json(res, 401, { error: 'not signed in' });
  }

  if (req.method === 'POST' && url === '/logout') {
    if (me) { presence.delete(me.id); broadcast(); }
    res.setHeader('Set-Cookie', 'cbsid=; Path=/; HttpOnly; SameSite=Lax; Secure; Max-Age=0');
    return json(res, 200, { ok: true });
  }

  if (req.method === 'POST' && url === '/settings') {
    if (!me) return json(res, 401, { error: 'not signed in' });
    return readJson(req, (b) => {
      const users = loadUsers();
      const u = users[me.id];
      if (b && typeof b.name === 'string' && b.name.trim()) u.name = b.name.trim().slice(0, 32);
      if (b && typeof b.icon === 'string' && [...b.icon.trim()].length) u.icon = [...b.icon.trim()][0];
      if (b && typeof b.color === 'string' && /^#[0-9a-f]{6}$/i.test(b.color)) u.color = b.color;
      saveUsers(users);
      const p = presence.get(me.id);
      if (p) { p.user = u; broadcast(); }
      return json(res, 200, { user: publicUser(u) });
    });
  }

  if (req.method === 'POST' && url === '/presence') {
    if (!me) return json(res, 401, { error: 'not signed in' });
    return readJson(req, (b) => {
      const tab = b && typeof b.tab === 'string' ? b.tab.slice(0, 24) : 'unknown';
      const prev = presence.get(me.id);
      presence.set(me.id, { user: me, tab, ts: Date.now() });
      if (!prev || prev.tab !== tab) broadcast();
      return json(res, 200, { ok: true });
    });
  }

  if (url === '/presence/stream') {
    if (!me) return json(res, 401, { error: 'not signed in' });
    res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-store', Connection: 'keep-alive' });
    res.write(`data: ${JSON.stringify({ users: roster() })}\n\n`);
    streams.add(res);
    const ping = setInterval(() => { try { res.write(': ping\n\n'); } catch {} }, 20_000);
    req.on('close', () => { clearInterval(ping); streams.delete(res); });
    return;
  }

  /* ------------------------------------------------------------ uploads */

  if (req.method === 'POST' && url === '/upload') {
    const type = req.headers['content-type'] || 'image/png';
    const supplied = decodeURIComponent(req.headers['x-filename'] || '');
    return body(req, 50 * 1024 * 1024, (buf) => {
      const ext = Object.entries(EXT).find(([, v]) => v === type.split(';')[0])?.[0] || 'png';
      let base = me ? me.username.replace(/[^\w.-]+/g, '-') : 'paste';
      if (supplied && /^[\w .-]+$/.test(supplied)) {
        const stem = path.basename(supplied, path.extname(supplied)).replace(/[^\w.-]+/g, '-');
        if (stem && stem.toLowerCase() !== 'image') base = stem.slice(0, 40);
      }
      let name = `${base}-${stamp()}.${ext}`;
      let n = 2;
      while (fs.existsSync(path.join(UPLOAD_DIR, name))) name = `${base}-${stamp()}-${n++}.${ext}`;
      fs.writeFile(path.join(UPLOAD_DIR, name), buf, (err) =>
        err ? json(res, 500, { error: String(err) })
            : json(res, 200, { name, path: path.join(UPLOAD_DIR, name), bytes: buf.length }));
    });
  }

  if (url === '/list') {
    const items = fs.readdirSync(UPLOAD_DIR).filter((n) => !n.startsWith('.')).map((n) => {
      const st = fs.statSync(path.join(UPLOAD_DIR, n));
      return { name: n, path: path.join(UPLOAD_DIR, n), bytes: st.size, mtime: st.mtimeMs };
    }).sort((a, b) => b.mtime - a.mtime);
    return json(res, 200, { items });
  }

  if (req.method === 'POST' && url === '/delete') {
    return readJson(req, (b) => {
      const full = safeUpload(b && b.name);
      if (!full) return json(res, 400, { error: 'bad name' });
      fs.unlink(full, (err) => err ? json(res, 500, { error: String(err) }) : json(res, 200, { ok: true }));
    });
  }

  const m = url.match(/^\/file\/([^/]+)$/);
  if (m) {
    const full = safeUpload(decodeURIComponent(m[1]));
    if (!full || !fs.existsSync(full)) { res.writeHead(404); return res.end('not found'); }
    res.writeHead(200, { 'Content-Type': EXT[path.extname(full).slice(1)] || 'application/octet-stream', 'Cache-Control': 'no-store' });
    return fs.createReadStream(full).pipe(res);
  }

  if (url === '/' || url === '') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
    return res.end(fs.readFileSync(path.join(DIR, 'paste.html'), 'utf8'));
  }

  res.writeHead(404, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ error: 'not found' }));
}).listen(PORT, '127.0.0.1', () => console.log(`claudebox hub on 127.0.0.1:${PORT}`));
