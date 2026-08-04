#!/usr/bin/env bash
# First-boot setup, then hand over to supervisord.
set -euo pipefail

export CB_SCREEN="${CB_SCREEN:-1920x1080x24}"

mkdir -p /srv/claudebox/uploads /opt/claudebox
chown -R claude:claude /srv/claudebox /opt/claudebox 2>/dev/null || true

# Secrets are generated on first run and persist in the volume.
if [ ! -f /opt/claudebox/keyring-pass ]; then
  openssl rand -base64 24 | tr -d '\n' > /opt/claudebox/keyring-pass
  chown claude:claude /opt/claudebox/keyring-pass
  chmod 600 /opt/claudebox/keyring-pass
fi

# In Docker everything is one origin, so the terminal lives at /terminal/
# rather than on its own port the way `tailscale serve` arranges it.
if ! grep -q 'window.CB_TERMINAL' /opt/novnc-web/index.html; then
  sed -i 's|<script>|<script>window.CB_TERMINAL="/terminal/";|' /opt/novnc-web/index.html
fi

# File Browser: first run creates the database and an admin account.
if [ ! -f /home/claude/filebrowser.db ]; then
  FB_PASS="${FILEBROWSER_PASSWORD:-$(openssl rand -base64 12 | tr -d '/+=' | head -c 16)}xy"
  sudo -u claude -H filebrowser config init -d /home/claude/filebrowser.db >/dev/null
  sudo -u claude -H filebrowser config set -d /home/claude/filebrowser.db \
    --address 127.0.0.1 --port 8080 --root / --baseurl /files >/dev/null
  sudo -u claude -H filebrowser users add claude "$FB_PASS" --perm.admin \
    -d /home/claude/filebrowser.db >/dev/null
  sudo -u claude -H filebrowser users update 1 --scope /srv/claudebox \
    -d /home/claude/filebrowser.db >/dev/null
  echo "$FB_PASS" > /opt/claudebox/filebrowser-pass
  chmod 600 /opt/claudebox/filebrowser-pass
  echo ">> File Browser login: claude / $FB_PASS"
fi

if ! grep -q CLAUDE_CODE_DISABLE_MOUSE /home/claude/.bashrc 2>/dev/null; then
  cat >> /home/claude/.bashrc <<'EOF'

# claudebox environment
export PATH="$HOME/.local/bin:$PATH"
export CLAUDE_CODE_DISABLE_MOUSE=1
export DISPLAY=:99
export DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/dbus-session
[ -f /etc/claudebox.env ] && . /etc/claudebox.env
claude() { command claude $CLAUDE_FLAGS "$@"; }
EOF
  chown claude:claude /home/claude/.bashrc
fi
[ -f /etc/claudebox.env ] || echo 'CLAUDE_FLAGS="--dangerously-skip-permissions --chrome"' > /etc/claudebox.env

# The wallpaper is rendered by the bundled Chromium, so it needs X up first.
if [ ! -f /usr/local/share/claudebox-wallpaper.png ]; then
  (
    for _ in $(seq 1 30); do
      sleep 2
      sudo -u claude -H DISPLAY=:99 xdpyinfo >/dev/null 2>&1 || continue
      sudo -u claude -H bash -lc "cat > /tmp/wp.mjs <<'EOF'
import { chromium } from '/usr/lib/node_modules/playwright/index.mjs';
const b = await chromium.launch({ headless: true });
const p = await b.newPage({ viewport: { width: 1920, height: 1080 } });
await p.goto('file:///opt/claudebox/wallpaper.html');
await p.waitForTimeout(1200);
await p.screenshot({ path: '/tmp/wallpaper.png' });
await b.close();
EOF
node /tmp/wp.mjs" >/dev/null 2>&1 && \
        install -m 0644 /tmp/wallpaper.png /usr/local/share/claudebox-wallpaper.png && \
        sudo -u claude -H DISPLAY=:99 pcmanfm --desktop-off >/dev/null 2>&1
      break
    done
  ) &
fi

echo ">> claudebox starting - open http://localhost:${CB_PORT:-8080}/ once it settles."
exec /usr/bin/supervisord -c /etc/supervisor/conf.d/claudebox.conf
