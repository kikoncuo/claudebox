#!/usr/bin/env bash
# claudebox installer - Claude Code + a Linux desktop, in your browser.
# Target: a dedicated Ubuntu 22.04+ / Debian 12+ host. Run as root.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USER_NAME="${CLAUDEBOX_USER:-claude}"
USER_HOME="/home/${USER_NAME}"
WORK_DIR="${CLAUDEBOX_WORK:-/srv/claudebox}"
DISPLAY_NUM="${CLAUDEBOX_DISPLAY:-:99}"
SCREEN="${CLAUDEBOX_SCREEN:-1920x1080x24}"
NOVNC_VER="v1.7.0"
TTYD_VER="1.7.7"

say()  { printf "\n\033[1;38;5;209m==>\033[0m \033[1m%s\033[0m\n" "$*"; }
warn() { printf "\033[1;33m !\033[0m %s\n" "$*"; }
die()  { printf "\033[1;31m x\033[0m %s\n" "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Run this as root."
. /etc/os-release 2>/dev/null || die "Cannot read /etc/os-release."
case "$ID" in ubuntu|debian) ;; *) die "Ubuntu or Debian required (found: $ID)." ;; esac
ARCH="$(dpkg --print-architecture)"

say "Installing packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  curl ca-certificates gnupg git tmux jq less procps python3 ripgrep \
  xvfb x11vnc websockify openbox tint2 pcmanfm feh scrot wmctrl xdotool \
  x11-xserver-utils fonts-liberation papirus-icon-theme \
  gnome-keyring libsecret-1-0 libsecret-tools dbus-x11 \
  sudo openssl

say "Creating the ${USER_NAME} user"
id "$USER_NAME" >/dev/null 2>&1 || useradd -m -s /bin/bash "$USER_NAME"
# Passwordless sudo: Claude Code refuses --dangerously-skip-permissions as root,
# so it runs as this user and escalates when it needs to.
echo "${USER_NAME} ALL=(ALL) NOPASSWD:ALL" > /tmp/claudebox-sudoers
visudo -cf /tmp/claudebox-sudoers >/dev/null || die "Generated sudoers file is invalid."
install -m 0440 -o root -g root /tmp/claudebox-sudoers "/etc/sudoers.d/${USER_NAME}"
rm -f /tmp/claudebox-sudoers
mkdir -p "$WORK_DIR/uploads"
chown -R "${USER_NAME}:${USER_NAME}" "$WORK_DIR"

say "Installing Node.js"
if ! command -v npm >/dev/null 2>&1; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash - >/dev/null
  apt-get install -y -qq nodejs
fi
# The NodeSource script can fail to register its repo yet still exit 0, leaving
# distro Node with no npm. Verify, and fall back to the official tarball.
if ! command -v npm >/dev/null 2>&1; then
  warn "apt Node install did not provide npm; falling back to nodejs.org tarball"
  case "$ARCH" in arm64) NA=arm64 ;; amd64) NA=x64 ;; *) die "Unsupported arch: $ARCH" ;; esac
  NF="$(curl -fsSL https://nodejs.org/dist/latest-v22.x/ \
        | grep -o "node-v22\.[0-9.]*-linux-${NA}\.tar\.xz" | head -1)"
  [ -n "$NF" ] || die "Could not resolve a Node 22 tarball."
  curl -fsSL "https://nodejs.org/dist/latest-v22.x/${NF}" -o /tmp/node.tar.xz
  tar xJf /tmp/node.tar.xz -C /usr/local --strip-components=1
  rm -f /tmp/node.tar.xz
fi
command -v node >/dev/null && command -v npm >/dev/null || die "Node/npm unavailable after install."


say "Installing ttyd"
case "$ARCH" in
  arm64) TA=aarch64 ;;
  amd64) TA=x86_64 ;;
  *) die "Unsupported architecture: $ARCH" ;;
esac
curl -fsSL -o /usr/local/bin/ttyd \
  "https://github.com/tsl0922/ttyd/releases/download/${TTYD_VER}/ttyd.${TA}"
chmod +x /usr/local/bin/ttyd

say "Installing noVNC ${NOVNC_VER}"
# Served under a version-stamped path so a browser cache can never pair new
# HTML with stale JavaScript across upgrades.
curl -fsSL -o /tmp/novnc.tar.gz \
  "https://github.com/novnc/noVNC/archive/refs/tags/${NOVNC_VER}.tar.gz"
rm -rf /opt/novnc /tmp/noVNC-*
tar xzf /tmp/novnc.tar.gz -C /tmp
mv "/tmp/noVNC-${NOVNC_VER#v}" /opt/novnc
rm -f /tmp/novnc.tar.gz
mkdir -p /opt/novnc-web
ln -sfn /opt/novnc "/opt/novnc-web/${NOVNC_VER//./}"
NOVNC_PATH="${NOVNC_VER//./}"

install -m 0644 "$REPO/web/clipboard-sync.js" /opt/novnc/app/clipboard-sync.js
python3 - "$NOVNC_PATH" <<'PY'
import io
p = "/opt/novnc/vnc.html"
s = io.open(p, encoding="utf-8").read()
anchor = 'import UI from "./app/ui.js";'
if "clipboard-sync.js" not in s and anchor in s:
    s = s.replace(anchor, anchor
        + '\n        import { installClipboardSync } from "./app/clipboard-sync.js";'
        + "\n        installClipboardSync(UI);", 1)
    io.open(p, "w", encoding="utf-8").write(s)
PY
# Back-compat for anyone holding a cached dashboard pointing at /vnc.html.
cat > /opt/novnc-web/vnc.html <<EOF
<!doctype html><meta charset="utf-8"><title>redirecting…</title>
<script>location.replace("/${NOVNC_PATH}/vnc.html" + location.search + location.hash);</script>
EOF

say "Installing File Browser"
FB_VER="$(curl -fsSL https://api.github.com/repos/filebrowser/filebrowser/releases/latest \
  | grep -m1 '"tag_name"' | cut -d'"' -f4)"
curl -fsSL -o /tmp/fb.tar.gz \
  "https://github.com/filebrowser/filebrowser/releases/download/${FB_VER}/linux-${ARCH}-filebrowser.tar.gz"
tar xzf /tmp/fb.tar.gz -C /tmp filebrowser
install -m 0755 /tmp/filebrowser /usr/local/bin/filebrowser
rm -f /tmp/fb.tar.gz /tmp/filebrowser

say "Installing Claude Code"
sudo -u "$USER_NAME" -H bash -lc 'curl -fsSL https://claude.ai/install.sh | bash' >/dev/null
grep -q '.local/bin' "$USER_HOME/.bashrc" \
  || echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$USER_HOME/.bashrc"

say "Installing Claude Desktop"
curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc \
  https://downloads.claude.ai/claude-desktop/key.asc
echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
  > /etc/apt/sources.list.d/claude-desktop.list
apt-get update -qq
apt-get install -y -qq claude-desktop || warn "Claude Desktop unavailable for this platform; continuing."

say "Installing Playwright + Chromium"
npm install -g playwright@latest >/dev/null 2>&1
playwright install-deps chromium >/dev/null 2>&1 || warn "Some Chromium deps failed; the browser may still work."
sudo -u "$USER_NAME" -H bash -lc 'playwright install chromium' >/dev/null
CHROME="$(find "$USER_HOME/.cache/ms-playwright" -maxdepth 3 -path '*chrome-linux64/chrome' | head -1)"
[ -n "$CHROME" ] || die "Chromium not found after install."
ln -sf "$CHROME" /usr/local/bin/chromium
ln -sf "$CHROME" /usr/local/bin/google-chrome

say "Installing claudebox files"
mkdir -p /opt/claudebox
install -m 0644 "$REPO/hub/hub.js"          /opt/claudebox/hub.js
install -m 0644 "$REPO/web/paste.html"      /opt/claudebox/paste.html
install -m 0644 "$REPO/web/wallpaper.html"  /opt/claudebox/wallpaper.html
install -m 0644 "$REPO/web/dashboard.html"  /opt/novnc-web/index.html
install -m 0755 "$REPO/bin/browser"            /usr/local/bin/browser
install -m 0755 "$REPO/bin/claude-app"         /usr/local/bin/claude-app
install -m 0755 "$REPO/bin/claudebox-serve.sh" /usr/local/bin/claudebox-serve.sh
chown -R "${USER_NAME}:${USER_NAME}" /opt/claudebox

install -m 0644 -o "$USER_NAME" -g "$USER_NAME" "$REPO/config/tmux.conf" "$USER_HOME/.tmux.conf"
sudo -u "$USER_NAME" mkdir -p "$USER_HOME/.config/pcmanfm/default" "$USER_HOME/.config/gtk-3.0" "$USER_HOME/Desktop"
install -m 0644 -o "$USER_NAME" -g "$USER_NAME" "$REPO/config/desktop-items-0.conf" \
  "$USER_HOME/.config/pcmanfm/default/desktop-items-0.conf"
install -m 0644 -o "$USER_NAME" -g "$USER_NAME" "$REPO/config/gtk-settings.ini" \
  "$USER_HOME/.config/gtk-3.0/settings.ini"
for f in "$REPO"/desktop/*.desktop; do
  install -m 0755 -o "$USER_NAME" -g "$USER_NAME" "$f" "$USER_HOME/Desktop/$(basename "$f")"
done

# Shell environment: Claude Code must not grab the mouse (it breaks browser text
# selection), and needs DISPLAY so it can drive the desktop browser.
if ! grep -q CLAUDE_CODE_DISABLE_MOUSE "$USER_HOME/.bashrc"; then
  cat >> "$USER_HOME/.bashrc" <<EOF

# claudebox environment
export CLAUDE_CODE_DISABLE_MOUSE=1
export DISPLAY=${DISPLAY_NUM}
export XDG_RUNTIME_DIR=/run/user/\$(id -u)
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus
[ -f /etc/claudebox.env ] && . /etc/claudebox.env
claude() { command claude \$CLAUDE_FLAGS "\$@"; }
EOF
fi
[ -f /etc/claudebox.env ] || cat > /etc/claudebox.env <<'EOF'
# Re-read every time Claude restarts, so changes here need only a Claude
# restart - not a new tmux session.
CLAUDE_FLAGS="--dangerously-skip-permissions --chrome"
EOF

say "Generating secrets"
if [ ! -f /opt/claudebox/keyring-pass ]; then
  openssl rand -base64 24 | tr -d '\n' > /opt/claudebox/keyring-pass
  chown "${USER_NAME}:${USER_NAME}" /opt/claudebox/keyring-pass
  chmod 600 /opt/claudebox/keyring-pass
fi
FB_PASS="$(openssl rand -base64 12 | tr -d '/+=' | head -c 16)"

say "Configuring File Browser"
FB_DB="${USER_HOME}/filebrowser.db"
if [ ! -f "$FB_DB" ]; then
  sudo -u "$USER_NAME" -H filebrowser config init -d "$FB_DB" >/dev/null
  sudo -u "$USER_NAME" -H filebrowser config set -d "$FB_DB" \
    --address 127.0.0.1 --port 8080 --root / --baseurl /files >/dev/null
  sudo -u "$USER_NAME" -H filebrowser users add "$USER_NAME" "${FB_PASS}extra" \
    --perm.admin -d "$FB_DB" >/dev/null
  sudo -u "$USER_NAME" -H filebrowser users update 1 --scope "$WORK_DIR" -d "$FB_DB" >/dev/null
  echo "${FB_PASS}extra" > /opt/claudebox/filebrowser-pass
  chmod 600 /opt/claudebox/filebrowser-pass
fi

say "Installing systemd units"
for u in "$REPO"/systemd/*.service; do
  install -m 0644 "$u" "/etc/systemd/system/$(basename "$u")"
done
systemctl daemon-reload
loginctl enable-linger "$USER_NAME" >/dev/null 2>&1 || true
sleep 2

systemctl enable --now xvfb openbox tint2 x11vnc novnc keyring >/dev/null 2>&1
sleep 3

say "Generating wallpaper"
sudo -u "$USER_NAME" -H bash -lc "cat > /tmp/wp.mjs <<'EOF'
import { chromium } from '/usr/lib/node_modules/playwright/index.mjs';
const b = await chromium.launch({ headless: true });
const p = await b.newPage({ viewport: { width: 1920, height: 1080 } });
await p.goto('file:///opt/claudebox/wallpaper.html');
await p.waitForTimeout(1200);
await p.screenshot({ path: '/tmp/wallpaper.png' });
await b.close();
EOF
node /tmp/wp.mjs" >/dev/null 2>&1 || warn "Wallpaper render failed; the desktop will be plain."
[ -f /tmp/wallpaper.png ] && install -m 0644 /tmp/wallpaper.png /usr/local/share/claudebox-wallpaper.png
rm -f /tmp/wp.mjs /tmp/wallpaper.png

systemctl enable --now desktop-icons chromium claude-desktop filebrowser claudebox-hub claudebox >/dev/null 2>&1

say "Installing Tailscale"
if ! command -v tailscale >/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh >/dev/null 2>&1
fi

cat <<EOF

  claudebox is installed. Two steps left, both need you:

  1. Join your tailnet:
       tailscale up --hostname=claudebox

     Then enable HTTPS certificates for your tailnet at
     https://login.tailscale.com/admin/dns  (HTTPS Certificates > Enable)

  2. Publish the interfaces (replace with your own ts.net name):
       tailscale serve --bg --https=8443 http://127.0.0.1:7681
       tailscale serve --bg --https=10000 http://127.0.0.1:6080
       tailscale serve --bg --https=10000 --set-path=/files http://127.0.0.1:8080
       tailscale serve --bg --https=10000 --set-path=/api   http://127.0.0.1:8090
       tailscale serve --bg --https=10000 --set-path=/paste http://127.0.0.1:8090

  Then open  https://<your-host>.ts.net:10000/  and create an account.

  File Browser login: ${USER_NAME} / \$(cat /opt/claudebox/filebrowser-pass)

  NOTE: nothing listens on a public interface - every service binds 127.0.0.1
  and Tailscale is the only way in. The terminal has passwordless sudo, so
  do not expose these ports directly to the internet.

EOF
